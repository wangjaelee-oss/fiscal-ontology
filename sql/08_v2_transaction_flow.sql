-- =====================================================================
-- 08_v2_transaction_flow.sql — v2 자금흐름·계약자·위험플래그 (v1.2)
-- 목적:
--   국→광역→기초→사업주체→계약자 4단계 자금흐름을 거래 단위로 추적,
--   계약자 실명·이해상충(SAME_PRINCIPAL)·위험플래그 검출 자료 보관.
-- 의존:
--   01_schema.sql (programs, activities), 02_age_graph.sql (fiscal_kg)
-- 출처 매핑:
--   data/synthetic/v2_rural_dev/v2_data.json → flows/contractors/recipients/flags
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. 1차 사업주체 (PrimaryRecipient) — 마을회·영농조합·지자체·법인 등
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS primary_recipients (
    entity_id        TEXT PRIMARY KEY,                  -- 합성: PR-0001, 실명연계 시 사업자번호 우선
    name             TEXT NOT NULL,
    type             TEXT CHECK (type IN ('마을회','영농조합','협동조합','지자체','민간단체','학교','기타')),
    representative   TEXT,
    address          TEXT,
    business_no      TEXT,                              -- NULL 허용(비법인)
    src              TEXT,                              -- 'synthetic' | 'narajangteo' | 'enaradoum' 등
    UNIQUE (business_no)
);
CREATE INDEX IF NOT EXISTS idx_pr_repr ON primary_recipients(representative);
CREATE INDEX IF NOT EXISTS idx_pr_addr ON primary_recipients(address);

-- ---------------------------------------------------------------------
-- 2. 계약자 (Contractor) — 시공·컨설팅·기자재 공급사
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS contractors (
    business_no      TEXT PRIMARY KEY,                  -- 사업자번호. 합성 시 BN-XXXXXXX
    name             TEXT NOT NULL,
    category         TEXT CHECK (category IN ('시공','컨설팅','기자재','용역','기타')),
    representative   TEXT,
    address          TEXT,
    establish_date   DATE,
    capital_million  NUMERIC(15,2),                     -- 자본금(백만원)
    src              TEXT
);
CREATE INDEX IF NOT EXISTS idx_ctr_repr ON contractors(representative);
CREATE INDEX IF NOT EXISTS idx_ctr_addr ON contractors(address);
CREATE INDEX IF NOT EXISTS idx_ctr_cat  ON contractors(category);

-- ---------------------------------------------------------------------
-- 3. 거래 (Transaction) — 4단계 자금흐름 노드
--    stage: 1=국고, 2=광역매칭, 3=기초매칭, 4=사업주체→계약자
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS transactions (
    txn_id           BIGSERIAL PRIMARY KEY,
    activity_code    TEXT NOT NULL,                     -- 세부/내역사업 코드 (programs.program_code 또는 activities.activity_code)
    fiscal_year      INT  NOT NULL,
    stage            SMALLINT NOT NULL CHECK (stage IN (1,2,3,4)),
    seq              INT NOT NULL,                      -- 같은 (activity_code, stage) 안의 순번
    from_party       TEXT NOT NULL,                     -- '국고' | 광역명 | 기초명 | recipient_id
    to_party         TEXT NOT NULL,                     -- 광역명 | 기초명 | recipient_id | business_no
    flow_type        TEXT,                              -- '교부금' | '보조금' | '용역계약' | '공사계약' 등
    amount_million   NUMERIC(15,2) NOT NULL,
    txn_date         DATE,
    contract_type    TEXT,                              -- 4단계 한정: '시공'|'컨설팅'|'기자재'|'용역'
    src              TEXT,
    UNIQUE (activity_code, fiscal_year, stage, seq)
);
CREATE INDEX IF NOT EXISTS idx_txn_act ON transactions(activity_code, fiscal_year);
CREATE INDEX IF NOT EXISTS idx_txn_stg ON transactions(stage);
CREATE INDEX IF NOT EXISTS idx_txn_to  ON transactions(to_party);

-- ---------------------------------------------------------------------
-- 4. 위험플래그 (RiskFlag)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS risk_flags (
    flag_id          BIGSERIAL PRIMARY KEY,
    flag_type        TEXT NOT NULL CHECK (flag_type IN (
        'self_dealing',          -- 자전거래 의심 (SAME_PRINCIPAL 매개)
        'unit_price_outlier',    -- 단가 이상치 (계약유형 평균+1.5σ 초과)
        'concentration_high',    -- 동일 계약자 다수 수주 (HHI 초과)
        'low_competition',       -- 입찰 경쟁률 저조 (1~2社)
        'execution_delay'        -- 사업 지연 (집행률 < 임계)
    )),
    severity         TEXT NOT NULL CHECK (severity IN ('low','medium','high')),
    subject_kind     TEXT NOT NULL CHECK (subject_kind IN ('activity','contractor','recipient','transaction')),
    subject_id       TEXT NOT NULL,
    fiscal_year      INT,
    description      TEXT,
    detection_rule   TEXT,                              -- 룰 식별자(예: 'rule_v1_self_dealing_addr_match')
    detected_at      TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    confidence       NUMERIC(4,3) DEFAULT 0.500,
    src              TEXT
);
CREATE INDEX IF NOT EXISTS idx_flag_type ON risk_flags(flag_type, severity);
CREATE INDEX IF NOT EXISTS idx_flag_sub  ON risk_flags(subject_kind, subject_id);
CREATE INDEX IF NOT EXISTS idx_flag_yr   ON risk_flags(fiscal_year);

-- ---------------------------------------------------------------------
-- 5. SAME_PRINCIPAL 관계 (이해상충 그래프 — Contractor↔PrimaryRecipient)
--    별도 테이블로 분리해 신뢰도(confidence) 정량화
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS same_principal_links (
    link_id          BIGSERIAL PRIMARY KEY,
    a_kind           TEXT NOT NULL CHECK (a_kind IN ('contractor','recipient')),
    a_id             TEXT NOT NULL,
    b_kind           TEXT NOT NULL CHECK (b_kind IN ('contractor','recipient')),
    b_id             TEXT NOT NULL,
    match_type       TEXT NOT NULL CHECK (match_type IN (
        'rep_only',       -- 대표자명만 동일
        'rep_addr',       -- 대표자+주소 동일 (강한 의심)
        'business_group', -- 사업자번호 그룹 동일 (DART/NICE)
        'address_only'    -- 주소만 동일 (약한 의심)
    )),
    confidence       NUMERIC(4,3) NOT NULL DEFAULT 0.700,
    detected_at      TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (a_kind, a_id, b_kind, b_id, match_type)
);
CREATE INDEX IF NOT EXISTS idx_spl_a ON same_principal_links(a_kind, a_id);
CREATE INDEX IF NOT EXISTS idx_spl_b ON same_principal_links(b_kind, b_id);

-- ---------------------------------------------------------------------
-- 6. AGE 그래프 라벨·엣지 추가 (v1.2)
--    AGE 1.6.0의 ag_graph 컬럼명이 버전마다 달라(오래된 oid vs 최근 graphid)
--    EXCEPTION 패턴으로 idempotent 보장.
-- ---------------------------------------------------------------------
LOAD 'age';
SET search_path = ag_catalog, "$user", public;

DO $age_labels$
DECLARE
    vlabels text[] := ARRAY['Transaction', 'Contractor', 'PrimaryRecipient', 'RiskFlag'];
    elabels text[] := ARRAY['HAS_TRANSACTION', 'RECEIVED_BY', 'CONTRACTED_BY', 'FLAGGED', 'SAME_PRINCIPAL'];
    lbl text;
BEGIN
    -- create_vlabel/create_elabel은 NAME 타입을 받음 → EXECUTE format()으로 동적 SQL 실행
    FOREACH lbl IN ARRAY vlabels LOOP
        BEGIN
            EXECUTE format('SELECT create_vlabel(%L, %L)', 'fiscal_kg', lbl);
            RAISE NOTICE 'created vlabel: %', lbl;
        EXCEPTION
            WHEN duplicate_table THEN RAISE NOTICE 'vlabel exists: %', lbl;
            WHEN OTHERS THEN RAISE NOTICE 'vlabel skip (%): %', SQLERRM, lbl;
        END;
    END LOOP;
    FOREACH lbl IN ARRAY elabels LOOP
        BEGIN
            EXECUTE format('SELECT create_elabel(%L, %L)', 'fiscal_kg', lbl);
            RAISE NOTICE 'created elabel: %', lbl;
        EXCEPTION
            WHEN duplicate_table THEN RAISE NOTICE 'elabel exists: %', lbl;
            WHEN OTHERS THEN RAISE NOTICE 'elabel skip (%): %', SQLERRM, lbl;
        END;
    END LOOP;
END
$age_labels$;

-- 인덱스
-- AGE의 properties는 agtype 타입. ->> (text 추출) 미지원.
-- 데이터 적재 시 GIN 인덱스 추가 권고 (현재는 카탈로그만 정의).
SET search_path = ag_catalog, "$user", public;
-- TODO(v1.3): AGE 데이터 적재 시 다음 형태로 GIN 인덱스 추가
-- CREATE INDEX IF NOT EXISTS idx_g_txn ON fiscal_kg."Transaction" USING gin (properties);
-- 현재는 관계형 transactions 테이블의 idx_txn_act/stg/to 인덱스로 대체 (분석 충분).

-- ---------------------------------------------------------------------
-- 7. 분석 뷰 — 자전거래/집중도 즉시 조회용
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v2_self_dealing_candidates AS
WITH same_p AS (
    SELECT a_id AS pr_id, b_id AS ctr_id, match_type, confidence
    FROM same_principal_links
    WHERE a_kind='recipient' AND b_kind='contractor'
    UNION ALL
    SELECT b_id, a_id, match_type, confidence
    FROM same_principal_links
    WHERE b_kind='recipient' AND a_kind='contractor'
)
SELECT
    t.activity_code,
    t.fiscal_year,
    pr.entity_id  AS recipient_id,
    pr.name       AS recipient_name,
    c.business_no AS contractor_bn,
    c.name        AS contractor_name,
    sp.match_type,
    sp.confidence,
    SUM(t.amount_million) AS total_amount_million
FROM transactions t
JOIN primary_recipients pr ON pr.entity_id = t.from_party AND t.stage = 4
JOIN contractors c         ON c.business_no = t.to_party
JOIN same_p sp ON sp.pr_id = pr.entity_id AND sp.ctr_id = c.business_no
GROUP BY t.activity_code, t.fiscal_year, pr.entity_id, pr.name,
         c.business_no, c.name, sp.match_type, sp.confidence
ORDER BY total_amount_million DESC;

CREATE OR REPLACE VIEW v2_contractor_concentration AS
SELECT
    activity_code,
    fiscal_year,
    to_party AS contractor_bn,
    COUNT(*) AS n_contracts,
    SUM(amount_million) AS total_amount,
    SUM(amount_million) / NULLIF(SUM(SUM(amount_million)) OVER (PARTITION BY activity_code, fiscal_year), 0)
        AS share
FROM transactions
WHERE stage = 4
GROUP BY activity_code, fiscal_year, to_party
ORDER BY activity_code, share DESC;

-- ---------------------------------------------------------------------
-- 8. 사용 예 (Cypher) — 1홉 자전거래 검출
-- ---------------------------------------------------------------------
-- SELECT * FROM cypher('fiscal_kg', $$
--   MATCH (a:Activity {activity_code:'2026_문화체육관광부_외래관광객유치 관광기반 조성'})
--         -[:HAS_TRANSACTION]->(t1:Transaction {stage:4})
--         -[:RECEIVED_BY]->(c:Contractor)
--   MATCH (a)-[:HAS_TRANSACTION]->(t2:Transaction {stage:4})
--         -[:RECEIVED_BY]->(p:PrimaryRecipient)
--   MATCH (c)-[:SAME_PRINCIPAL]-(p)
--   RETURN c.name, p.name, t1.amount_million, t2.amount_million
-- $$) AS (ctr agtype, recip agtype, ctr_amt agtype, recip_amt agtype);
