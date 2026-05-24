-- =====================================================================
-- 01_schema.sql — 관계형 백본 스키마
-- 그래프(02_age_graph.sql)와 dual-write 하여 정형 SQL/BI에 즉시 사용
-- AGE 그래프는 분석·다중홉 트래버설용, 관계형은 BI/감사 추적용
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS age;
-- pgvector는 RAG 단계에서만 필요. apache/age 이미지에 미포함이라
-- 임시로 주석 처리. 추후 pgvector 별도 설치 후 활성화.
-- CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- v1.1.1: 일반 관계형 테이블은 public 스키마에, AGE 그래프(fiscal_kg)는 별도 분리.
-- 이전에 SET search_path = ag_catalog 라인 때문에 테이블이 ag_catalog에 잘못 들어갔음.
-- 02_age_graph.sql 에서만 search_path를 ag_catalog로 변경.

-- ---------------------------------------------------------------------
-- 1. 코드 마스터 (시드 데이터로 적재)
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS sectors (
    sector_code      TEXT PRIMARY KEY,                 -- §6 16개 분야
    name             TEXT NOT NULL UNIQUE,
    cofog_code       TEXT,                              -- COFOG 매핑(선택)
    notes            TEXT
);

CREATE TABLE IF NOT EXISTS subsectors (
    subsector_code   TEXT PRIMARY KEY,
    sector_code      TEXT NOT NULL REFERENCES sectors(sector_code),
    name             TEXT NOT NULL,
    UNIQUE (sector_code, name)
);

CREATE TABLE IF NOT EXISTS ministries (
    org_code         TEXT PRIMARY KEY,                 -- 행안부 조직코드
    name             TEXT NOT NULL,
    parent_org_code  TEXT REFERENCES ministries(org_code),
    org_type         TEXT CHECK (org_type IN ('부','처','청','위원회','책임운영기관','산하공공기관'))
);

CREATE TABLE IF NOT EXISTS accounts (
    account_code     TEXT PRIMARY KEY,
    name             TEXT NOT NULL,
    kind             TEXT CHECK (kind IN ('일반회계','특별회계','기업특별회계','책임운영기관특별회계'))
);

CREATE TABLE IF NOT EXISTS funds (
    fund_code        TEXT PRIMARY KEY,
    name             TEXT NOT NULL,
    kind             TEXT CHECK (kind IN ('사업성','사회보험성','계정성','금융성'))
);

-- ---------------------------------------------------------------------
-- 2. 사업(Program) — 시계열 스냅샷
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS programs (
    program_code     TEXT NOT NULL,                    -- 디브레인 사업코드
    fiscal_year      INT  NOT NULL,
    name             TEXT NOT NULL,
    sector_code      TEXT REFERENCES sectors(sector_code),
    subsector_code   TEXT REFERENCES subsectors(subsector_code),
    org_code         TEXT REFERENCES ministries(org_code),
    program_type     TEXT CHECK (program_type IN ('직접','보조','출연','공모','포뮬러','기타')),
    period_start     DATE,
    period_end       DATE,
    is_pfs_target    BOOLEAN,                           -- 예비타당성조사 대상 여부
    eval_grade       TEXT,                              -- 자율평가 결과
    src_doc_uri      TEXT,                              -- BBS 원문 URI
    PRIMARY KEY (program_code, fiscal_year)
);

CREATE INDEX IF NOT EXISTS idx_programs_sector ON programs(sector_code);
CREATE INDEX IF NOT EXISTS idx_programs_org ON programs(org_code);
CREATE INDEX IF NOT EXISTS idx_programs_name_trgm ON programs USING gin (name gin_trgm_ops);

-- 단위·세부·내역사업 (자기참조 트리, v1.1)
CREATE TABLE IF NOT EXISTS activities (
    activity_code    TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    program_code     TEXT NOT NULL,
    parent_activity_code TEXT,                          -- 단위→세부→내역 자기참조
    name             TEXT NOT NULL,
    level            TEXT CHECK (level IN ('단위사업','세부사업','내역사업')),
    -- v1.1: 내역사업까지 자체 속성을 가질 수 있도록 확장
    description      TEXT,                              -- "사업 내용" 본문 발췌
    amount_million_krw NUMERIC(20,3),                   -- 내역 단위 본예산 (LLM 추출)
    program_type     TEXT CHECK (program_type IN ('직접','보조','출연','공모','포뮬러','기타')),
    src_doc_uri      TEXT,                              -- 추출 근거 문서
    PRIMARY KEY (activity_code, fiscal_year),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_activities_parent ON activities(parent_activity_code, fiscal_year);
CREATE INDEX IF NOT EXISTS idx_activities_level ON activities(level, fiscal_year);
CREATE INDEX IF NOT EXISTS idx_activities_name_trgm ON activities USING gin (name gin_trgm_ops);

-- ---------------------------------------------------------------------
-- 3. 재원 흐름 — Program → Account/Fund (시계열 금액)
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS program_funding (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    budget_kind      TEXT CHECK (budget_kind IN ('본예산','추경','결산')),
    account_code     TEXT REFERENCES accounts(account_code),
    fund_code        TEXT REFERENCES funds(fund_code),
    amount_million_krw NUMERIC(20,3) NOT NULL,
    exec_amount_million_krw NUMERIC(20,3),
    exec_rate_pct    NUMERIC(7,2),
    carry_over_million_krw NUMERIC(20,3),
    unused_million_krw NUMERIC(20,3),
    PRIMARY KEY (program_code, fiscal_year, budget_kind, COALESCE(account_code,''), COALESCE(fund_code,'')),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE CASCADE,
    CHECK (account_code IS NOT NULL OR fund_code IS NOT NULL)
);

-- ---------------------------------------------------------------------
-- 3-b. 내역사업 단위 재원 흐름 — v1.1 신규
-- 세부사업 합계 = Σ(내역사업 amount_million_krw) 정합성 검증의 근거
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS activity_funding (
    activity_code    TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    budget_kind      TEXT CHECK (budget_kind IN ('본예산','추경','결산')),
    account_code     TEXT REFERENCES accounts(account_code),
    fund_code        TEXT REFERENCES funds(fund_code),
    amount_million_krw NUMERIC(20,3) NOT NULL,
    exec_amount_million_krw NUMERIC(20,3),
    exec_rate_pct    NUMERIC(7,2),
    PRIMARY KEY (activity_code, fiscal_year, budget_kind, COALESCE(account_code,''), COALESCE(fund_code,'')),
    FOREIGN KEY (activity_code, fiscal_year) REFERENCES activities(activity_code, fiscal_year) ON DELETE CASCADE,
    CHECK (account_code IS NOT NULL OR fund_code IS NOT NULL)
);

-- ---------------------------------------------------------------------
-- 4. 성과지표 (KPI) — v1.1: 세부사업 + 내역사업 모두에 부착 가능
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS kpis (
    program_code     TEXT NOT NULL,                    -- 항상 세부사업 BIZ_ID
    fiscal_year      INT  NOT NULL,
    kpi_seq          INT  NOT NULL,
    name             TEXT NOT NULL,
    type             TEXT CHECK (type IN ('산출','결과','효과')),
    target_value     NUMERIC(20,4),
    actual_value     NUMERIC(20,4),
    unit             TEXT,
    weight           NUMERIC(5,2),
    -- v1.1: 내역사업 단위 KPI 부착 (NULL이면 세부사업 KPI)
    activity_code    TEXT,
    PRIMARY KEY (program_code, fiscal_year, kpi_seq),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE CASCADE,
    FOREIGN KEY (activity_code, fiscal_year) REFERENCES activities(activity_code, fiscal_year) ON DELETE SET NULL
);

-- ---------------------------------------------------------------------
-- 5. 전달체계 / 수혜자
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS deliverers (
    deliverer_code   TEXT PRIMARY KEY,
    name             TEXT NOT NULL,
    level            TEXT CHECK (level IN ('중앙','광역','기초','민간위탁','산하공공기관')),
    org_code         TEXT REFERENCES ministries(org_code)
);

CREATE TABLE IF NOT EXISTS program_delivery (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    step_no          INT  NOT NULL,                    -- 전달 단계 (1=중앙→광역, 2=광역→기초 ...)
    deliverer_code   TEXT NOT NULL REFERENCES deliverers(deliverer_code),
    legal_basis      TEXT,
    -- v1.1: 내역사업 단위 전달체계 (내역에 따라 채널이 다를 수 있음)
    activity_code    TEXT,
    PRIMARY KEY (program_code, fiscal_year, step_no, COALESCE(activity_code,'')),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE CASCADE,
    FOREIGN KEY (activity_code, fiscal_year) REFERENCES activities(activity_code, fiscal_year) ON DELETE SET NULL
);

CREATE TABLE IF NOT EXISTS beneficiaries (
    beneficiary_code TEXT PRIMARY KEY,
    name             TEXT NOT NULL,
    category         TEXT CHECK (category IN ('개인','기업','지자체','대학','법인','단체','기타'))
);

CREATE TABLE IF NOT EXISTS program_benefits (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    beneficiary_code TEXT NOT NULL REFERENCES beneficiaries(beneficiary_code),
    scale_value      NUMERIC(20,3),                    -- 인원·건수·억원 등
    scale_unit       TEXT,
    method           TEXT,                              -- 직접지급·간접보조·바우처 등
    -- v1.1: 내역사업 단위 수혜자 매핑 (NULL이면 세부사업 전체 수혜자)
    activity_code    TEXT,
    PRIMARY KEY (program_code, fiscal_year, beneficiary_code, COALESCE(activity_code,'')),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE CASCADE,
    FOREIGN KEY (activity_code, fiscal_year) REFERENCES activities(activity_code, fiscal_year) ON DELETE SET NULL
);

-- ---------------------------------------------------------------------
-- 6. 법적 근거 / 매칭 / 평가
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS legal_basis (
    law_id           TEXT NOT NULL,
    article_no       TEXT NOT NULL,
    law_name         TEXT NOT NULL,
    effective_date   DATE,
    PRIMARY KEY (law_id, article_no)
);

CREATE TABLE IF NOT EXISTS program_legal_basis (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    law_id           TEXT NOT NULL,
    article_no       TEXT NOT NULL,
    PRIMARY KEY (program_code, fiscal_year, law_id, article_no),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE CASCADE,
    FOREIGN KEY (law_id, article_no) REFERENCES legal_basis(law_id, article_no)
);

CREATE TABLE IF NOT EXISTS program_match (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    counterpart_level TEXT CHECK (counterpart_level IN ('광역','기초','민간')),
    match_pct        NUMERIC(5,2),                      -- 매칭비율 (%)
    PRIMARY KEY (program_code, fiscal_year, counterpart_level),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS program_evaluation (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    eval_kind        TEXT CHECK (eval_kind IN ('자율','메타','심층')),
    grade            TEXT CHECK (grade IN ('우수','보통','미흡','매우미흡')),
    evaluator        TEXT,
    summary          TEXT,
    PRIMARY KEY (program_code, fiscal_year, eval_kind),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE CASCADE
);

-- ---------------------------------------------------------------------
-- 7. 공모사업 보조 정보
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS competitive_projects (
    project_code     TEXT PRIMARY KEY,
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    name             TEXT NOT NULL,
    eligibility_text TEXT,                              -- 자격요건 원문
    eligible_levels  TEXT[],                            -- {'지자체','대학','민간단체',...}
    apply_period_start DATE,
    apply_period_end DATE,
    announcement_url TEXT,
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year)
);

-- ---------------------------------------------------------------------
-- 8. 비정형 본문 청크 + 임베딩 (GraphRAG의 vector leg)
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS doc_chunks (
    chunk_id         BIGSERIAL PRIMARY KEY,
    program_code     TEXT,
    fiscal_year      INT,
    activity_code    TEXT,                              -- v1.1: 내역사업까지 청크 link
    section          TEXT,                              -- 사업개요/근거/내용/재원/추진체계/성과지표/수혜자/내역사업
    chunk_seq        INT,
    text             TEXT NOT NULL,
    src_doc_uri      TEXT,
    -- v1.1.1: pgvector 미설치 시 embedding 컬럼·인덱스 비활성. RAG 단계에서 ALTER로 추가.
    -- embedding        vector(1024),
    FOREIGN KEY (program_code, fiscal_year) REFERENCES programs(program_code, fiscal_year) ON DELETE SET NULL,
    FOREIGN KEY (activity_code, fiscal_year) REFERENCES activities(activity_code, fiscal_year) ON DELETE SET NULL
);

CREATE INDEX IF NOT EXISTS idx_doc_chunks_program ON doc_chunks(program_code, fiscal_year);
CREATE INDEX IF NOT EXISTS idx_doc_chunks_section ON doc_chunks(section);
-- pgvector 활성 시 추가:
-- CREATE INDEX IF NOT EXISTS idx_doc_chunks_embed ON doc_chunks USING hnsw (embedding vector_cosine_ops);

-- ---------------------------------------------------------------------
-- 9. 적재 추적·감사 로그
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS ingest_log (
    id               BIGSERIAL PRIMARY KEY,
    source           TEXT NOT NULL,                    -- 'openapi:ExpenditureBudgetTimeSeries' / 'bbs:UOPKOBSA01'
    fiscal_year      INT,
    fetched_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    rows_in          INT,
    rows_out         INT,
    status           TEXT CHECK (status IN ('ok','partial','error')),
    note             TEXT
);

CREATE TABLE IF NOT EXISTS extraction_log (
    id               BIGSERIAL PRIMARY KEY,
    program_code     TEXT,
    fiscal_year      INT,
    section          TEXT,
    model            TEXT,
    tokens_in        INT,
    tokens_out       INT,
    validation_pass  BOOLEAN,
    validation_msg   TEXT,
    extracted_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
