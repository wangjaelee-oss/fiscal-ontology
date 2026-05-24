-- =====================================================================
-- 05_evaluations.sql — 재정사업평가결과 KG 연결 (열린재정 OpenAPI)
--
-- 출처: /op/ko/br/selectPgrvRsltList.do (열린재정 → 성과관리 → 성과평가결과)
-- 7개 평가체계: 재난안전·보조사업연장·일자리·국가균형발전·RnD·중소기업지원·복권기금
-- 등급: 매우우수/우수/양호/보통/미흡/매우미흡/개선필요/감액/통폐합/단계적폐지/즉시폐지 등
-- =====================================================================

-- 1) 평가체계 마스터
CREATE TABLE IF NOT EXISTS evaluation_systems (
    eval_system_code TEXT PRIMARY KEY,        -- 슬러그(영문 ID)
    name             TEXT NOT NULL,            -- 한글명 (evlSstNm)
    description      TEXT,
    governance_body  TEXT                       -- 운영 부처 (기재부/행안부/고용부/산업부 등)
);

INSERT INTO evaluation_systems (eval_system_code, name, governance_body) VALUES
    ('disaster_safety',     '재난안전사업평가',       '행정안전부'),
    ('subsidy_extension',   '보조사업연장평가',       '기획재정부'),
    ('jobs',                '일자리사업평가',         '고용노동부'),
    ('balanced_dev',        '국가균형발전사업평가',   '국가균형발전위원회'),
    ('rnd',                 'RnD사업평가',            '과학기술정보통신부'),
    ('sme_support',         '중소기업지원사업평가',   '중소벤처기업부'),
    ('lottery_fund',        '복권기금평가',           '복권위원회')
ON CONFLICT DO NOTHING;

-- 2) 평가결과 사실 테이블
-- evlSayNm = "사업명(내역사업명)" 형식이므로 둘 다 보존
CREATE TABLE IF NOT EXISTS evaluation_results (
    eval_id              SERIAL PRIMARY KEY,
    eval_acnt_yr         INT         NOT NULL,                  -- 평가연도 (evlAcntYr)
    offc_nm              TEXT        NOT NULL,                  -- 소관 부처명
    eval_system_code     TEXT        REFERENCES evaluation_systems(eval_system_code),
    eval_system_name_raw TEXT        NOT NULL,                  -- evlSstNm 원본
    pgm_nm               TEXT,                                  -- 단위/세부사업명 (pgmNm)
    eval_say_nm          TEXT        NOT NULL,                  -- 평가대상 사업명 (evlSayNm; "본명(내역명)")
    program_part         TEXT,                                  -- 본명 (괄호 앞)
    detail_part          TEXT,                                  -- 내역명 (괄호 안)
    grade                TEXT,                                  -- 등급 (pfinBizEvlCrtrNm)
    acnt_nm              TEXT,                                  -- 회계명 (acntNm)
    src_url              TEXT,                                  -- 원본 페이지
    src_extracted_at     TIMESTAMP   DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_eval_results_year      ON evaluation_results(eval_acnt_yr);
CREATE INDEX IF NOT EXISTS idx_eval_results_offc      ON evaluation_results(offc_nm);
CREATE INDEX IF NOT EXISTS idx_eval_results_pgm       ON evaluation_results(pgm_nm);
CREATE INDEX IF NOT EXISTS idx_eval_results_program   ON evaluation_results(program_part);
CREATE INDEX IF NOT EXISTS idx_eval_results_detail    ON evaluation_results(detail_part);
CREATE INDEX IF NOT EXISTS idx_eval_results_system    ON evaluation_results(eval_system_code);

-- 3) programs ↔ evaluation_results 매칭 (사업명 정규화 일치 결과)
CREATE TABLE IF NOT EXISTS program_evaluation_link (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    eval_id          INT  NOT NULL REFERENCES evaluation_results(eval_id),
    match_method     TEXT NOT NULL,                    -- exact_pgm | exact_say | norm_pgm | norm_say
    match_score      NUMERIC(4,3),                     -- 0~1 (정규화 매칭은 1.0, 부분 매칭은 그 미만)
    matched_at       TIMESTAMP DEFAULT now(),
    PRIMARY KEY (program_code, fiscal_year, eval_id),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year)
);

CREATE INDEX IF NOT EXISTS idx_pel_year_eval ON program_evaluation_link(fiscal_year, eval_id);

-- 4) activities(내역사업) ↔ evaluation_results 매칭 (있는 경우)
CREATE TABLE IF NOT EXISTS activity_evaluation_link (
    activity_code    TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    eval_id          INT  NOT NULL REFERENCES evaluation_results(eval_id),
    match_method     TEXT NOT NULL,
    match_score      NUMERIC(4,3),
    matched_at       TIMESTAMP DEFAULT now(),
    PRIMARY KEY (activity_code, fiscal_year, eval_id)
);

-- 5) 분석 뷰 — 2026 본예산 사업의 최근 평가등급
CREATE OR REPLACE VIEW v_program_latest_eval AS
SELECT DISTINCT ON (p.program_code, p.fiscal_year)
    p.program_code,
    p.fiscal_year,
    p.name             AS program_name,
    e.eval_acnt_yr     AS eval_year,
    e.eval_system_name_raw,
    e.grade,
    e.eval_say_nm,
    pel.match_method,
    pel.match_score
FROM programs p
JOIN program_evaluation_link pel
  ON pel.program_code = p.program_code
 AND pel.fiscal_year  = p.fiscal_year
JOIN evaluation_results e
  ON e.eval_id = pel.eval_id
WHERE p.fiscal_year = 2026
ORDER BY p.program_code, p.fiscal_year, e.eval_acnt_yr DESC;

-- 6) 분석 뷰 — 평가체계별 등급분포 (2025 평가결과 기준)
CREATE OR REPLACE VIEW v_eval_grade_dist AS
SELECT
    eval_acnt_yr,
    eval_system_name_raw,
    grade,
    COUNT(*) AS n
FROM evaluation_results
GROUP BY eval_acnt_yr, eval_system_name_raw, grade
ORDER BY eval_acnt_yr DESC, eval_system_name_raw, n DESC;
