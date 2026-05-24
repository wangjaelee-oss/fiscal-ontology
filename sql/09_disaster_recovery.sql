-- ============================================================================
-- 09_disaster_recovery.sql  —  Ontology v1.3 재해복구 슬라이스
-- 적용 전제: 01_schema.sql, 02_age_graph.sql, 05_evaluations.sql,
--             08_v2_transaction_flow.sql 적재 완료
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. 신규 테이블
-- ----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS disaster_event (
    event_id            TEXT PRIMARY KEY,                 -- D-{kind}-{YYYYMMDD}-{region}-{seq}
    kind                TEXT NOT NULL CHECK (kind IN
                          ('산불','풍수해','산사태','지진','가뭄','태풍','대설','기타')),
    start_date          DATE NOT NULL,
    end_date            DATE,
    region_codes        TEXT[],                           -- 법정동코드 배열
    damage_area_ha      NUMERIC,
    damage_amount_million NUMERIC,
    declared_disaster_zone BOOLEAN DEFAULT FALSE,         -- 특별재난지역 선포 여부
    casualties          INT,
    evacuees            INT,
    source              TEXT,                             -- '산림청산불통계' | 'NDMS' | '재난연감'
    created_at          TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_disaster_event_date ON disaster_event (start_date);
CREATE INDEX IF NOT EXISTS idx_disaster_event_kind ON disaster_event (kind);
CREATE INDEX IF NOT EXISTS idx_disaster_event_region ON disaster_event USING GIN (region_codes);

CREATE TABLE IF NOT EXISTS recovery_site (
    site_id             TEXT PRIMARY KEY,                 -- S-{event_id}-{seq}
    event_id            TEXT REFERENCES disaster_event(event_id),
    region_code         TEXT NOT NULL,
    lat                 NUMERIC,
    lon                 NUMERIC,
    area_ha             NUMERIC,
    restoration_type    TEXT CHECK (restoration_type IN
                          ('복구조림','사방','임도','하천복원','항만보강','사면녹화',
                           '산불피해목제거','병해충방제','기타')),
    severity            TEXT,                             -- '전소'|'일부소실'|'심각'|'경미'
    pre_existing_use    TEXT,                             -- 시공 전 토지이용
    geom                BYTEA,                            -- PostGIS 사용 시 GEOMETRY
    created_at          TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_recovery_site_event ON recovery_site (event_id);
CREATE INDEX IF NOT EXISTS idx_recovery_site_region ON recovery_site (region_code);

CREATE TABLE IF NOT EXISTS recovery_site_activity (   -- M:N RecoverySite ↔ Activity
    site_id             TEXT REFERENCES recovery_site(site_id),
    activity_code       TEXT,                             -- BIZ_ID 8자리
    fiscal_year         INT,
    contract_amount_million NUMERIC,
    area_ha             NUMERIC,
    PRIMARY KEY (site_id, activity_code, fiscal_year)
);

CREATE TABLE IF NOT EXISTS restoration_outcome (
    site_id             TEXT REFERENCES recovery_site(site_id),
    fiscal_year         INT NOT NULL,
    t_plus_n            INT NOT NULL CHECK (t_plus_n IN (1, 3, 5, 7)),
    survival_rate       NUMERIC,                          -- %
    defect_count        INT DEFAULT 0,
    defect_repair_cost_million NUMERIC,
    monitor_method      TEXT CHECK (monitor_method IN
                          ('현장조사','위성NDVI','드론','혼합','문헌')),
    data_source_doc     TEXT,
    created_at          TIMESTAMPTZ DEFAULT now(),
    PRIMARY KEY (site_id, fiscal_year, t_plus_n)
);

CREATE INDEX IF NOT EXISTS idx_outcome_low_survival
    ON restoration_outcome (survival_rate) WHERE survival_rate < 60;

CREATE TABLE IF NOT EXISTS permit (
    permit_id           TEXT PRIMARY KEY,
    permit_type         TEXT CHECK (permit_type IN
                          ('산림기술자','산림사업법인','건설업등록증','기술용역업','기타')),
    cert_number         TEXT,
    holder_business_no  TEXT,                             -- 보유법인 사업자번호 (자연인은 NULL)
    holder_name         TEXT,                             -- 자연인일 경우 이름 (해시값 권장)
    issue_date          DATE,
    expire_date         DATE,
    source              TEXT
);

CREATE INDEX IF NOT EXISTS idx_permit_holder ON permit (holder_business_no);
CREATE INDEX IF NOT EXISTS idx_permit_cert ON permit (cert_number);

CREATE TABLE IF NOT EXISTS contractor_permit (
    business_no         TEXT,                             -- contractor PK 참조
    permit_id           TEXT REFERENCES permit(permit_id),
    valid_year          INT,
    PRIMARY KEY (business_no, permit_id, valid_year)
);

CREATE TABLE IF NOT EXISTS contractor_site (
    business_no         TEXT,
    site_id             TEXT REFERENCES recovery_site(site_id),
    contract_id         TEXT,                             -- G2B 입찰계약번호
    start_date          DATE,
    end_date            DATE,
    subcontract_chain   JSONB,                            -- 재하도급 체인
    PRIMARY KEY (business_no, site_id, contract_id)
);

CREATE INDEX IF NOT EXISTS idx_contractor_site_bn ON contractor_site (business_no);
CREATE INDEX IF NOT EXISTS idx_contractor_site_site ON contractor_site (site_id);

-- ----------------------------------------------------------------------------
-- 2. activity_snapshot 슬라이스 플래그
-- ----------------------------------------------------------------------------

ALTER TABLE activity_snapshot
    ADD COLUMN IF NOT EXISTS disaster_slice_flag BOOLEAN DEFAULT FALSE,
    ADD COLUMN IF NOT EXISTS disaster_slice_kind TEXT;     -- '산불'|'풍수해'|'산사태'|'복합'

-- 슬라이스 분류 함수: 사업명·소관부처 기반 1차 라벨링
CREATE OR REPLACE FUNCTION fn_classify_disaster_slice(
    p_activity_name TEXT, p_program_name TEXT, p_org_code TEXT
) RETURNS TABLE (slice_flag BOOLEAN, slice_kind TEXT) AS $$
DECLARE
    full_text TEXT := COALESCE(p_activity_name,'') || ' ' || COALESCE(p_program_name,'');
BEGIN
    -- R&D, 보험, 정보화는 시공 슬라이스 제외
    IF full_text ~ '(R&D|연구개발|보험|정보화|모니터링|예보|예찰)' THEN
        RETURN QUERY SELECT FALSE, NULL::TEXT;
        RETURN;
    END IF;

    -- 부처 화이트리스트
    IF p_org_code NOT IN ('1400000','1741000','1480000','1543000','1192000') THEN
        RETURN QUERY SELECT FALSE, NULL::TEXT;
        RETURN;
    END IF;

    -- 산불·산림복구 (산림청)
    IF full_text ~ '(산불|산림복원|복구조림|사방사업|숲가꾸기|임도|산림병해충방제|산림재해)' THEN
        RETURN QUERY SELECT TRUE,
            CASE WHEN full_text ~ '산불' THEN '산불'
                 WHEN full_text ~ '산사태' THEN '산사태'
                 ELSE '복합' END;
        RETURN;
    END IF;

    -- 풍수해·홍수 (환경부, 행안부)
    IF full_text ~ '(홍수|풍수해|수문조사|하천복원|제방|재해위험지역정비)' THEN
        RETURN QUERY SELECT TRUE, '풍수해'::TEXT;
        RETURN;
    END IF;

    -- 항만 (해수부)
    IF full_text ~ '(재해안전항만|방파제|접안시설|항만보강)' THEN
        RETURN QUERY SELECT TRUE, '태풍'::TEXT;
        RETURN;
    END IF;

    -- 농가재해 (농림부)
    IF full_text ~ '재해대책비' AND p_org_code = '1543000' THEN
        RETURN QUERY SELECT TRUE, '복합'::TEXT;
        RETURN;
    END IF;

    RETURN QUERY SELECT FALSE, NULL::TEXT;
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- 일괄 라벨링
UPDATE activity_snapshot a
SET (disaster_slice_flag, disaster_slice_kind) = (
    SELECT slice_flag, slice_kind
    FROM fn_classify_disaster_slice(a.name, p.name, m.org_code)
)
FROM program_snapshot p
JOIN ministry m ON p.org_code = m.org_code
WHERE a.program_code = p.program_code
  AND a.fiscal_year = p.fiscal_year
  AND a.level = '세부사업';

CREATE INDEX IF NOT EXISTS idx_activity_disaster_slice
    ON activity_snapshot (disaster_slice_flag, fiscal_year)
    WHERE disaster_slice_flag = TRUE;

-- ----------------------------------------------------------------------------
-- 3. 머터리얼라이즈드 뷰 — 슬라이스 통합
-- ----------------------------------------------------------------------------

CREATE MATERIALIZED VIEW IF NOT EXISTS mv_disaster_recovery_slice AS
WITH contract_agg AS (
    SELECT
        cs.activity_code, cs.fiscal_year,
        COUNT(DISTINCT cs.contract_id) AS contract_count,
        SUM(cs.contract_amount_million) AS total_amount_million,
        AVG(CASE WHEN c.establish_date >= (cs.fiscal_year || '-01-01')::date - INTERVAL '1 year'
                 THEN 1.0 ELSE 0.0 END) AS new_firm_share_lt_1yr,
        -- HHI: 상위 점유율 제곱합 (간이)
        SUM(POWER(cs.contract_amount_million / NULLIF(SUM(cs.contract_amount_million)
            OVER (PARTITION BY cs.activity_code, cs.fiscal_year), 0), 2)) AS hhi
    FROM (
        SELECT business_no, contract_id, start_date, end_date,
               EXTRACT(YEAR FROM start_date)::INT AS fiscal_year,
               (SELECT activity_code FROM recovery_site_activity rsa
                WHERE rsa.site_id = contractor_site.site_id LIMIT 1) AS activity_code,
               (SELECT contract_amount_million FROM recovery_site_activity rsa
                WHERE rsa.site_id = contractor_site.site_id LIMIT 1) AS contract_amount_million
        FROM contractor_site
    ) cs
    JOIN contractor c ON c.business_no = cs.business_no
    WHERE cs.activity_code IS NOT NULL
    GROUP BY cs.activity_code, cs.fiscal_year
),
outcome_agg AS (
    SELECT
        rsa.activity_code,
        AVG(o.survival_rate) FILTER (WHERE o.t_plus_n = 3) AS avg_survival_t3,
        AVG(o.survival_rate) FILTER (WHERE o.t_plus_n = 5) AS avg_survival_t5,
        SUM(o.defect_repair_cost_million) AS total_defect_cost
    FROM recovery_site_activity rsa
    JOIN restoration_outcome o ON o.site_id = rsa.site_id
    GROUP BY rsa.activity_code
)
SELECT
    a.activity_code,
    a.name                          AS activity_name,
    a.fiscal_year,
    a.disaster_slice_kind,
    p.program_code,
    p.name                          AS program_name,
    m.org_code,
    m.name                          AS ministry_name,
    e.evl_grade,
    e.evl_system,
    COALESCE(c.contract_count, 0)   AS contract_count,
    COALESCE(c.total_amount_million,0) AS contract_amount_million,
    COALESCE(c.new_firm_share_lt_1yr,0) AS new_firm_share_lt_1yr,
    COALESCE(c.hhi, 0)              AS contract_hhi,
    o.avg_survival_t3,
    o.avg_survival_t5,
    o.total_defect_cost
FROM activity_snapshot a
JOIN program_snapshot p USING (program_code, fiscal_year)
JOIN ministry m ON p.org_code = m.org_code
LEFT JOIN evaluation_result e
       ON e.activity_code = a.activity_code AND e.evl_year = a.fiscal_year
LEFT JOIN contract_agg c
       ON c.activity_code = a.activity_code AND c.fiscal_year = a.fiscal_year
LEFT JOIN outcome_agg o
       ON o.activity_code = a.activity_code
WHERE a.disaster_slice_flag = TRUE
WITH NO DATA;

CREATE UNIQUE INDEX IF NOT EXISTS idx_mv_dr_slice_pk
    ON mv_disaster_recovery_slice (activity_code, fiscal_year);
CREATE INDEX IF NOT EXISTS idx_mv_dr_slice_ministry
    ON mv_disaster_recovery_slice (ministry_name, fiscal_year);

-- ----------------------------------------------------------------------------
-- 4. RiskFlag 자동검출 함수 (5종 신규)
-- ----------------------------------------------------------------------------

-- 4-1. 메뚜기 법인 검출
CREATE OR REPLACE FUNCTION fn_detect_meottugi_firm(p_year INT)
RETURNS INT AS $$
DECLARE inserted_count INT;
BEGIN
    WITH event_dom AS (
        SELECT
            e.event_id,
            cs.business_no,
            count(DISTINCT cs.site_id) AS sites_won,
            (SELECT count(DISTINCT site_id) FROM recovery_site rs
             WHERE rs.event_id = e.event_id) AS total_sites,
            c.establish_date
        FROM disaster_event e
        JOIN recovery_site rs ON rs.event_id = e.event_id
        JOIN contractor_site cs ON cs.site_id = rs.site_id
        JOIN contractor c ON c.business_no = cs.business_no
        WHERE EXTRACT(YEAR FROM e.start_date) = p_year
          AND c.establish_date BETWEEN e.start_date - INTERVAL '90 days'
                                  AND e.start_date + INTERVAL '90 days'
        GROUP BY e.event_id, cs.business_no, c.establish_date,
                 e.start_date
    )
    INSERT INTO risk_flag (flag_type, severity, subject_kind, subject_id,
                           description, detection_rule, confidence, created_at)
    SELECT 'meottugi_firm', 'high', 'contractor', business_no,
           format('event=%s sites_won=%s/%s established=%s',
                  event_id, sites_won, total_sites, establish_date),
           'event_window_90d AND dominance_30pct',
           round(1.0 * sites_won / NULLIF(total_sites,0), 3),
           now()
    FROM event_dom
    WHERE 1.0 * sites_won / NULLIF(total_sites,0) > 0.3
    ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS inserted_count = ROW_COUNT;
    RETURN inserted_count;
END;
$$ LANGUAGE plpgsql;

-- 4-2. 자격증 대여 검출
CREATE OR REPLACE FUNCTION fn_detect_permit_lending()
RETURNS INT AS $$
DECLARE inserted_count INT;
BEGIN
    WITH cert_share AS (
        SELECT
            p.cert_number,
            count(DISTINCT cp.business_no) AS n_firms,
            array_agg(DISTINCT cp.business_no) AS firms
        FROM permit p
        JOIN contractor_permit cp ON cp.permit_id = p.permit_id
        WHERE p.permit_type = '산림기술자'
        GROUP BY p.cert_number
        HAVING count(DISTINCT cp.business_no) >= 2
    )
    INSERT INTO risk_flag (flag_type, severity, subject_kind, subject_id,
                           description, detection_rule, confidence, created_at)
    SELECT 'permit_lending', 'high', 'permit', cert_number,
           format('cert shared by %s firms: %s', n_firms, firms),
           'shared_cert_holders >= 2',
           1.0,
           now()
    FROM cert_share
    ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS inserted_count = ROW_COUNT;
    RETURN inserted_count;
END;
$$ LANGUAGE plpgsql;

-- 4-3. 활착률 저하
CREATE OR REPLACE FUNCTION fn_detect_low_survival(p_threshold NUMERIC DEFAULT 60.0)
RETURNS INT AS $$
DECLARE inserted_count INT;
BEGIN
    INSERT INTO risk_flag (flag_type, severity, subject_kind, subject_id,
                           description, detection_rule, confidence, created_at)
    SELECT 'low_survival', 'high', 'site', site_id,
           format('t+%s survival_rate=%s%% (threshold=%s%%)',
                  t_plus_n, survival_rate, p_threshold),
           format('survival_rate(t+%s) < %s', t_plus_n, p_threshold),
           round((p_threshold - survival_rate) / p_threshold, 3),
           now()
    FROM restoration_outcome
    WHERE t_plus_n = 3
      AND survival_rate IS NOT NULL
      AND survival_rate < p_threshold
    ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS inserted_count = ROW_COUNT;
    RETURN inserted_count;
END;
$$ LANGUAGE plpgsql;

-- 4-4. 담합 의심 컨소시엄
CREATE OR REPLACE FUNCTION fn_detect_consortium_repeat()
RETURNS INT AS $$
DECLARE inserted_count INT;
BEGIN
    WITH pair_count AS (
        SELECT
            LEAST(cs1.business_no, cs2.business_no)   AS bn_a,
            GREATEST(cs1.business_no, cs2.business_no) AS bn_b,
            count(*) AS shared_contracts
        FROM contractor_site cs1
        JOIN contractor_site cs2
          ON cs1.contract_id = cs2.contract_id
         AND cs1.business_no < cs2.business_no
        GROUP BY 1, 2
        HAVING count(*) > 3
    )
    INSERT INTO risk_flag (flag_type, severity, subject_kind, subject_id,
                           description, detection_rule, confidence, created_at)
    SELECT 'consortium_repeat', 'medium', 'contractor_pair',
           bn_a || '-' || bn_b,
           format('repeat consortium %s times', shared_contracts),
           'shared_contracts > 3',
           LEAST(1.0, shared_contracts / 10.0),
           now()
    FROM pair_count
    ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS inserted_count = ROW_COUNT;
    RETURN inserted_count;
END;
$$ LANGUAGE plpgsql;

-- 4-5. 재해 후 신설 집중수주
CREATE OR REPLACE FUNCTION fn_detect_post_disaster_setup()
RETURNS INT AS $$
DECLARE inserted_count INT;
BEGIN
    WITH region_share AS (
        SELECT
            unnest(e.region_codes) AS region_code,
            cs.business_no,
            count(DISTINCT cs.site_id) AS sites_won,
            (SELECT count(DISTINCT site_id) FROM recovery_site rs
              JOIN disaster_event e2 ON rs.event_id = e2.event_id
             WHERE unnest(e2.region_codes) = unnest(e.region_codes)) AS region_total
        FROM disaster_event e
        JOIN recovery_site rs ON rs.event_id = e.event_id
        JOIN contractor_site cs ON cs.site_id = rs.site_id
        JOIN contractor c ON c.business_no = cs.business_no
        WHERE c.establish_date BETWEEN e.start_date AND e.start_date + INTERVAL '180 days'
        GROUP BY 1, cs.business_no, e.region_codes
    )
    INSERT INTO risk_flag (flag_type, severity, subject_kind, subject_id,
                           description, detection_rule, confidence, created_at)
    SELECT 'post_disaster_setup', 'medium', 'contractor', business_no,
           format('region=%s share=%s/%s', region_code, sites_won, region_total),
           'newcomer_180d AND regional_share > 0.5',
           round(1.0 * sites_won / NULLIF(region_total,0), 3),
           now()
    FROM region_share
    WHERE 1.0 * sites_won / NULLIF(region_total,0) > 0.5
    ON CONFLICT DO NOTHING;
    GET DIAGNOSTICS inserted_count = ROW_COUNT;
    RETURN inserted_count;
END;
$$ LANGUAGE plpgsql;

-- ----------------------------------------------------------------------------
-- 5. AGE 그래프 라벨 추가 (apache_age 사용 시)
-- ----------------------------------------------------------------------------

-- 라벨/엣지 등록 (graph_name='fiscal_kg' 가정)
-- SELECT * FROM ag_catalog.create_vlabel('fiscal_kg', 'DisasterEvent');
-- SELECT * FROM ag_catalog.create_vlabel('fiscal_kg', 'RecoverySite');
-- SELECT * FROM ag_catalog.create_vlabel('fiscal_kg', 'RestorationOutcome');
-- SELECT * FROM ag_catalog.create_vlabel('fiscal_kg', 'Permit');
-- SELECT * FROM ag_catalog.create_elabel('fiscal_kg', 'RECOVERY_OF');
-- SELECT * FROM ag_catalog.create_elabel('fiscal_kg', 'RESTORED_BY');
-- SELECT * FROM ag_catalog.create_elabel('fiscal_kg', 'SITE_OUTCOME');
-- SELECT * FROM ag_catalog.create_elabel('fiscal_kg', 'WORKED_ON');
-- SELECT * FROM ag_catalog.create_elabel('fiscal_kg', 'HOLDS_PERMIT');
-- SELECT * FROM ag_catalog.create_elabel('fiscal_kg', 'OCCURRED_NEAR');

-- ----------------------------------------------------------------------------
-- 6. 위험플래그 일괄 갱신 (cron 권장: 일1회)
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION fn_refresh_disaster_recovery_kg(p_year INT)
RETURNS TABLE (rule TEXT, inserted INT) AS $$
BEGIN
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_disaster_recovery_slice;
    RETURN QUERY SELECT 'meottugi_firm', fn_detect_meottugi_firm(p_year);
    RETURN QUERY SELECT 'permit_lending', fn_detect_permit_lending();
    RETURN QUERY SELECT 'low_survival', fn_detect_low_survival(60.0);
    RETURN QUERY SELECT 'consortium_repeat', fn_detect_consortium_repeat();
    RETURN QUERY SELECT 'post_disaster_setup', fn_detect_post_disaster_setup();
END;
$$ LANGUAGE plpgsql;

-- 사용 예: SELECT * FROM fn_refresh_disaster_recovery_kg(2026);

COMMIT;
