-- =====================================================================
-- 02_age_graph.sql — Apache AGE 그래프 정의
-- =====================================================================

LOAD 'age';
SET search_path = ag_catalog, "$user", public;

-- 그래프 생성 (idempotent)
SELECT create_graph('fiscal_kg')
WHERE NOT EXISTS (SELECT 1 FROM ag_graph WHERE name = 'fiscal_kg');

-- ---------------------------------------------------------------------
-- 정점(Vertex) 라벨
-- ---------------------------------------------------------------------
SELECT create_vlabel('fiscal_kg', 'Program');
SELECT create_vlabel('fiscal_kg', 'Activity');         -- 단위·세부·내역사업 모두 동일 라벨, level 속성으로 구분
SELECT create_vlabel('fiscal_kg', 'Ministry');
SELECT create_vlabel('fiscal_kg', 'Account');
SELECT create_vlabel('fiscal_kg', 'Fund');
SELECT create_vlabel('fiscal_kg', 'Sector');
SELECT create_vlabel('fiscal_kg', 'Subsector');
SELECT create_vlabel('fiscal_kg', 'KPI');
SELECT create_vlabel('fiscal_kg', 'Beneficiary');
SELECT create_vlabel('fiscal_kg', 'Deliverer');
SELECT create_vlabel('fiscal_kg', 'LegalBasis');
SELECT create_vlabel('fiscal_kg', 'Project');

-- ---------------------------------------------------------------------
-- 간선(Edge) 라벨
-- ---------------------------------------------------------------------
SELECT create_elabel('fiscal_kg', 'ADMINISTERED_BY');
SELECT create_elabel('fiscal_kg', 'HAS_ACTIVITY');     -- Program → 단위사업
SELECT create_elabel('fiscal_kg', 'HAS_SUB');          -- Activity → 하위 Activity (단위→세부, 세부→내역)
SELECT create_elabel('fiscal_kg', 'BELONGS_TO_SECTOR');
SELECT create_elabel('fiscal_kg', 'FUNDED_BY');
SELECT create_elabel('fiscal_kg', 'MEASURED_BY');
SELECT create_elabel('fiscal_kg', 'BENEFITS');
SELECT create_elabel('fiscal_kg', 'DELIVERED_VIA');
SELECT create_elabel('fiscal_kg', 'GROUNDED_IN');
SELECT create_elabel('fiscal_kg', 'MATCHED_BY');
SELECT create_elabel('fiscal_kg', 'PARTICIPATES_IN');
SELECT create_elabel('fiscal_kg', 'EVALUATED_AS');

-- ---------------------------------------------------------------------
-- 자주 쓰는 인덱스 (AGE는 정점 키 인덱스 권장)
-- ---------------------------------------------------------------------
-- AGE는 라벨 테이블에 직접 인덱스 가능
CREATE INDEX IF NOT EXISTS idx_program_code
    ON fiscal_kg."Program" USING btree ((properties->>'program_code'));
CREATE INDEX IF NOT EXISTS idx_program_year
    ON fiscal_kg."Program" USING btree ((properties->>'fiscal_year'));
CREATE INDEX IF NOT EXISTS idx_ministry_code
    ON fiscal_kg."Ministry" USING btree ((properties->>'org_code'));
CREATE INDEX IF NOT EXISTS idx_activity_code
    ON fiscal_kg."Activity" USING btree ((properties->>'activity_code'));
CREATE INDEX IF NOT EXISTS idx_activity_level
    ON fiscal_kg."Activity" USING btree ((properties->>'level'));

-- 사용 예 (Cypher):
--   SELECT * FROM cypher('fiscal_kg', $$
--     MATCH (p:Program {sector_code:'080', fiscal_year:2026})-[r:FUNDED_BY]->(a)
--     RETURN p.name, type(a), r.amount_million_krw
--   $$) AS (name agtype, src_kind agtype, amount agtype);
