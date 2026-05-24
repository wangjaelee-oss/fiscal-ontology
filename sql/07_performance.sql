-- =====================================================================
-- 07_performance.sql — 성과계획서·성과보고서 데이터 KG 연결
--
-- 출처: 열린재정 UOPKOBRA02 (성과목표관리)의 4개 ajax endpoint
--   selectStgyGoalFrscAltPlanList — 전략목표·미션·비전 (성과계획서)
--   selectRltGoalSituInfo          — 결과목표 상황 (성과목표 단위)
--   selectPgmRltIndcList           — 사업 성과지표 (성과지표 본체)
--   selectRltEvlList               — 결과평가 (성과보고서 자체평가)
--
-- 계층: 부처 → 전략목표 → 성과목표(결과목표) → 성과지표 → 사업
-- =====================================================================

-- 1) 부처 마스터 (성과 데이터에 등장하는 부처) — ministries와는 별도 시드
CREATE TABLE IF NOT EXISTS perf_offices (
    offc_cd      TEXT PRIMARY KEY,
    name         TEXT,                                  -- 부처명 (수집 응답에서 추출)
    mission      TEXT,                                  -- 미션 (해당 부처의 최신 연도)
    vision       TEXT,
    discovered_at TIMESTAMP DEFAULT now()
);

-- 2) 전략목표 (성과계획서)
CREATE TABLE IF NOT EXISTS perf_strategic_goals (
    perf_year     INT  NOT NULL,
    offc_cd       TEXT NOT NULL,
    goal_seq      TEXT NOT NULL,                        -- 1, 2, 3, ...
    goal_ord_nm   TEXT,                                 -- "전략목표 Ⅰ"
    goal_nm       TEXT NOT NULL,                        -- "경제 반등과 성장잠재력 제고에 주력한다"
    goal_lup_ord  TEXT,                                 -- 정렬 순서
    bdg_amount    NUMERIC,                              -- 당해 예산금액 (단위: 억원)
    bdg_ratio     NUMERIC,                              -- 비율(%)
    PRIMARY KEY (perf_year, offc_cd, goal_seq)
);
CREATE INDEX IF NOT EXISTS idx_strategic_offc ON perf_strategic_goals(offc_cd);

-- 3) 결과목표(성과목표)
CREATE TABLE IF NOT EXISTS perf_result_goals (
    perf_year         INT  NOT NULL,
    offc_cd           TEXT NOT NULL,
    stgy_goal_seq     TEXT NOT NULL,                    -- 상위 전략목표
    rlt_goal_pry_seq  TEXT NOT NULL,                    -- 결과목표 PK 일부
    rlt_goal_ord_nm   TEXT,                             -- "결과목표 Ⅰ-1"
    rlt_goal_nm       TEXT NOT NULL,
    PRIMARY KEY (perf_year, offc_cd, stgy_goal_seq, rlt_goal_pry_seq)
);
CREATE INDEX IF NOT EXISTS idx_rlt_offc ON perf_result_goals(offc_cd);

-- 4) 성과지표 (selectPgmRltIndcList의 detail)
CREATE TABLE IF NOT EXISTS perf_indicators (
    perf_year         INT  NOT NULL,
    offc_cd           TEXT NOT NULL,
    stgy_goal_seq     TEXT,                             -- 상위 전략목표
    rlt_goal_seq      TEXT,                             -- 상위 결과목표
    indc_seq          TEXT NOT NULL,                    -- 지표 순서
    indc_nm           TEXT,                             -- 지표명
    pgm_nm            TEXT,                             -- 단위/세부사업명
    target_value      NUMERIC,                          -- 목표값
    actual_value      NUMERIC,                          -- 실적값
    achieve_rate      NUMERIC,                          -- 달성률(%)
    indc_unit         TEXT,                             -- 단위
    indc_type         TEXT,                             -- 산출/결과/효과
    raw_json          JSONB,                            -- 원본 (필드명 다양)
    PRIMARY KEY (perf_year, offc_cd, indc_seq, COALESCE(rlt_goal_seq, ''), COALESCE(stgy_goal_seq, ''))
);
CREATE INDEX IF NOT EXISTS idx_indc_offc ON perf_indicators(offc_cd);
CREATE INDEX IF NOT EXISTS idx_indc_pgm ON perf_indicators(pgm_nm);

-- 5) 자체평가 (selectRltEvlList) — 성과보고서의 평가 코멘트
CREATE TABLE IF NOT EXISTS perf_self_evals (
    perf_year       INT  NOT NULL,
    offc_cd         TEXT NOT NULL,
    eval_seq        TEXT NOT NULL,
    eval_target     TEXT,                               -- 평가 대상 (전략/결과/사업)
    eval_grade      TEXT,                               -- 자체평가 등급
    eval_comment    TEXT,                               -- 평가 코멘트
    raw_json        JSONB,
    PRIMARY KEY (perf_year, offc_cd, eval_seq)
);

-- 6) programs ↔ perf_indicators 매칭
-- match_method:
--   exact_pgm  — programs.name (prefix 제거) == indicator.pgm_nm
--   norm_pgm   — 정규화 일치
--   keyword    — 부분 키워드 hit (>=8자 사업명)
CREATE TABLE IF NOT EXISTS program_perf_link (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    perf_year        INT  NOT NULL,
    offc_cd          TEXT NOT NULL,
    indc_seq         TEXT NOT NULL,
    rlt_goal_seq     TEXT,
    stgy_goal_seq    TEXT,
    match_method     TEXT NOT NULL,
    match_score      NUMERIC(4,3),
    PRIMARY KEY (program_code, fiscal_year, perf_year, offc_cd, indc_seq,
                 COALESCE(rlt_goal_seq, ''), COALESCE(stgy_goal_seq, '')),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year)
);

CREATE INDEX IF NOT EXISTS idx_ppl_year ON program_perf_link(fiscal_year);
CREATE INDEX IF NOT EXISTS idx_ppl_perf ON program_perf_link(perf_year);

-- 7) 분석 뷰 — 미달성 성과지표가 있는 2026 본예산 사업
CREATE OR REPLACE VIEW v_program_indicator_gap AS
SELECT
    p.program_code,
    p.name                               AS program_name,
    pf.amount_million_krw / 1000         AS billion_krw,
    pi.perf_year,
    pi.indc_nm,
    pi.target_value,
    pi.actual_value,
    pi.achieve_rate,
    pi.indc_unit,
    sg.goal_nm                           AS strategic_goal,
    rg.rlt_goal_nm                       AS result_goal
FROM programs p
JOIN program_perf_link ppl
    ON ppl.program_code = p.program_code AND ppl.fiscal_year = p.fiscal_year
JOIN perf_indicators pi
    ON pi.perf_year = ppl.perf_year
   AND pi.offc_cd  = ppl.offc_cd
   AND pi.indc_seq = ppl.indc_seq
LEFT JOIN program_funding pf
    ON pf.program_code = p.program_code AND pf.fiscal_year = 2026 AND pf.budget_kind='본예산'
LEFT JOIN perf_strategic_goals sg
    ON sg.perf_year = pi.perf_year AND sg.offc_cd = pi.offc_cd AND sg.goal_seq = pi.stgy_goal_seq
LEFT JOIN perf_result_goals rg
    ON rg.perf_year = pi.perf_year AND rg.offc_cd = pi.offc_cd
   AND rg.stgy_goal_seq = pi.stgy_goal_seq AND rg.rlt_goal_pry_seq = pi.rlt_goal_seq
WHERE p.fiscal_year = 2026
  AND pi.achieve_rate IS NOT NULL
  AND pi.achieve_rate < 100
ORDER BY pf.amount_million_krw DESC NULLS LAST, pi.achieve_rate ASC;
