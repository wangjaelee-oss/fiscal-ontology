-- =====================================================================
-- 04_v11_extra.sql — 누락된 v1.1 테이블 일괄 생성
-- (loader.py가 INSERT하는 테이블 중 01_schema.sql에서 누락된 것 정정)
-- =====================================================================

CREATE TABLE IF NOT EXISTS beneficiaries (
    beneficiary_code TEXT PRIMARY KEY,
    name             TEXT NOT NULL,
    category         TEXT
);

CREATE TABLE IF NOT EXISTS deliverers (
    deliverer_code   TEXT PRIMARY KEY,
    name             TEXT NOT NULL,
    level            TEXT,
    org_code         TEXT
);

-- COALESCE는 PRIMARY KEY 안에 못 쓰므로 UNIQUE INDEX 패턴 사용
CREATE TABLE IF NOT EXISTS program_benefits (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    beneficiary_code TEXT NOT NULL,
    scale_value      NUMERIC(20,3),
    scale_unit       TEXT,
    method           TEXT,
    activity_code    TEXT
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_pb_uq ON program_benefits
    (program_code, fiscal_year, beneficiary_code, COALESCE(activity_code,''));

CREATE TABLE IF NOT EXISTS program_delivery (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    step_no          INT  NOT NULL,
    deliverer_code   TEXT NOT NULL,
    legal_basis      TEXT,
    activity_code    TEXT
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_pd_uq ON program_delivery
    (program_code, fiscal_year, step_no, COALESCE(activity_code,''));

CREATE TABLE IF NOT EXISTS competitive_projects (
    project_code     TEXT PRIMARY KEY,
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    name             TEXT NOT NULL,
    eligibility_text TEXT,
    eligible_levels  TEXT[],
    apply_period_start DATE,
    apply_period_end DATE,
    announcement_url TEXT
);

CREATE TABLE IF NOT EXISTS program_match (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    counterpart_level TEXT,
    match_pct        NUMERIC(5,2),
    PRIMARY KEY (program_code, fiscal_year, counterpart_level)
);

CREATE TABLE IF NOT EXISTS program_evaluation (
    program_code     TEXT NOT NULL,
    fiscal_year      INT  NOT NULL,
    eval_kind        TEXT,
    grade            TEXT,
    evaluator        TEXT,
    summary          TEXT,
    PRIMARY KEY (program_code, fiscal_year, eval_kind)
);

CREATE TABLE IF NOT EXISTS doc_chunks (
    chunk_id         BIGSERIAL PRIMARY KEY,
    program_code     TEXT,
    fiscal_year      INT,
    activity_code    TEXT,
    section          TEXT,
    chunk_seq        INT,
    text             TEXT NOT NULL,
    src_doc_uri      TEXT
);
CREATE INDEX IF NOT EXISTS idx_doc_chunks_program ON doc_chunks(program_code, fiscal_year);
CREATE INDEX IF NOT EXISTS idx_doc_chunks_section ON doc_chunks(section);

CREATE TABLE IF NOT EXISTS ingest_log (
    id               BIGSERIAL PRIMARY KEY,
    source           TEXT NOT NULL,
    fiscal_year      INT,
    fetched_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    rows_in          INT,
    rows_out         INT,
    status           TEXT,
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
