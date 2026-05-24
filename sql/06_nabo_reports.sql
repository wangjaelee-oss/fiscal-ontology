-- =====================================================================
-- 06_nabo_reports.sql — 국회예산정책처(NABO) 사업평가 보고서 KG 연결
--
-- 출처: nabo.go.kr — 분석보고서 > 예산·결산분석 및 사업평가 (key=2509090001)
-- 부서: *사업평가과/팀, 공공기관평가과 등 (사용자가 463건 분류)
-- =====================================================================

-- 1) NABO 보고서 마스터
CREATE TABLE IF NOT EXISTS nabo_reports (
    nabo_idx        INT  PRIMARY KEY,                -- nabo.go.kr 게시판 idx
    title           TEXT NOT NULL,
    dept            TEXT,                              -- 발행 부서 (예: 사회행정사업평가과)
    pub_date        DATE,                              -- 발간일
    pdf_url         TEXT,
    pdf_local       TEXT,                              -- 로컬 경로
    pdf_size        BIGINT,
    body_text       TEXT,                              -- 추출된 본문 (앞 200KB만)
    src_view_url    TEXT,                              -- 상세 페이지 URL (역링크용)
    extracted_at    TIMESTAMP DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_nabo_pub_date ON nabo_reports(pub_date DESC);
CREATE INDEX IF NOT EXISTS idx_nabo_dept     ON nabo_reports(dept);
CREATE INDEX IF NOT EXISTS idx_nabo_title_trgm ON nabo_reports USING gin (title gin_trgm_ops);

-- 2) programs ↔ nabo_reports 매칭
-- match_method:
--   title_keyword  — 보고서 제목에서 사업 핵심키워드 hit (예: "지역사랑상품권" → 행안부 지역사랑상품권 사업)
--   body_keyword   — 본문에서 사업명 hit (정확한 정규화 일치)
--   body_partial   — 본문에서 사업명 부분 일치 (norm 길이 >= 5, hit 수 >= 3)
CREATE TABLE IF NOT EXISTS program_nabo_link (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    nabo_idx         INT  NOT NULL REFERENCES nabo_reports(nabo_idx),
    match_method     TEXT NOT NULL,
    match_score      NUMERIC(4,3),
    keyword_hit      TEXT,                              -- 매칭에 사용된 키워드/사업명 토큰
    n_body_hit       INT,                               -- 본문에서 등장 횟수
    matched_at       TIMESTAMP DEFAULT now(),
    PRIMARY KEY (program_code, fiscal_year, nabo_idx),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year)
);

CREATE INDEX IF NOT EXISTS idx_pnl_fiscal ON program_nabo_link(fiscal_year);
CREATE INDEX IF NOT EXISTS idx_pnl_nabo   ON program_nabo_link(nabo_idx);

-- 3) 종합 분석 뷰 — 2026 사업의 (열린재정 평가등급 + NABO 보고서)
CREATE OR REPLACE VIEW v_program_full_eval AS
SELECT
    p.program_code,
    p.fiscal_year,
    p.name                                AS program_name,
    pf.amount_million_krw / 1000          AS billion_krw,
    -- 열린재정 평가
    COUNT(DISTINCT pel.eval_id)           AS n_eval,
    STRING_AGG(DISTINCT e.grade, ' / ')   AS eval_grades,
    MAX(e.eval_acnt_yr)                   AS latest_eval_yr,
    -- NABO 보고서
    COUNT(DISTINCT pnl.nabo_idx)          AS n_nabo,
    STRING_AGG(DISTINCT n.title, ' | ' ORDER BY n.title) AS nabo_titles
FROM programs p
LEFT JOIN program_funding pf
    ON pf.program_code = p.program_code AND pf.fiscal_year = 2026 AND pf.budget_kind='본예산'
LEFT JOIN program_evaluation_link pel
    ON pel.program_code = p.program_code AND pel.fiscal_year = p.fiscal_year
   AND pel.match_method NOT LIKE '%_offc_diff'
LEFT JOIN evaluation_results e ON e.eval_id = pel.eval_id
LEFT JOIN program_nabo_link pnl
    ON pnl.program_code = p.program_code AND pnl.fiscal_year = p.fiscal_year
LEFT JOIN nabo_reports n ON n.nabo_idx = pnl.nabo_idx
WHERE p.fiscal_year = 2026
GROUP BY p.program_code, p.fiscal_year, p.name, pf.amount_million_krw;

-- 4) 분석 뷰 — 미흡 평가 + NABO 보고서가 있는 사업 (권고 리포트 v2 데이터)
CREATE OR REPLACE VIEW v_priority_review_targets AS
SELECT
    v.program_name,
    v.billion_krw,
    v.eval_grades,
    v.latest_eval_yr,
    v.n_nabo,
    v.nabo_titles
FROM v_program_full_eval v
WHERE v.eval_grades ~ '(미흡|매우미흡|개선필요|감액|감축|단계적폐지|즉시폐지|통폐합)'
   OR v.n_nabo > 0
ORDER BY v.billion_krw DESC NULLS LAST;
