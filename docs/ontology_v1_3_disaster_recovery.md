# Ontology v1.3 — 재해복구 사업 슬라이스 (Disaster Recovery)

본 문서는 v1.2(거래흐름·계약자·이해상충)의 위에 **자연재해 복구 사업** 슬라이스를
얹어 산불·풍수해·산사태 복구 카르텔 의혹을 그래프 쿼리로 검증 가능하게 만드는
확장 설계이다. SBS 2026-05-05 보도("산불 카르텔, 메뚜기 유령법인") 후속 분석에서
출발하여 부처 횡단으로 일반화한다.

설계 근거:
- v1.1: `docs/ontology_v1.md` §0~§7 (Program/Activity/Account/Fund/KPI 등)
- v1.2: `docs/ontology_v1.md` §8 (Transaction/Contractor/PrimaryRecipient/RiskFlag)
- 평가 데이터: `data/raw/evaluations/all_eval_results.json` 6,766건 / 5개 핵심 부처 187건
- 외부 데이터: 나라장터 G2B / e나라도움 / 지방재정365 / 행안부 재난연감

## 0. 슬라이스 범위 정의

### 0-1. 슬라이스 대상 부처·세부사업 (1차)

| 부처 | 단위사업(pgmNm) | 대표 세부사업(evlSayNm) | 시공 비중 |
|------|------------------|---------------------------|-----------|
| 산림청 | 산림재난관리 | 산불방지대책, 사방사업, 산사태재난경계피난, 산림헬기 | **상** |
| 산림청 | 산림자원보호 | 산림복원, 산림병해충방제, 산림재해대책비 | **상** |
| 산림청 | 산림자원 및 산업육성 | 조림, 숲가꾸기, 임도시설, 임업인재해복구긴급지원 | **상** |
| 행안부 | 안전관리 | 재해위험지역정비(보조) | **상** |
| 행안부 | 재난안전기술개발 | (R&D 다수 — 시공 슬라이스 제외) | 하 |
| 환경부 | 수자원정책 및 홍수관리 | 수문조사시설 설치 및 개선, 홍수예보 | 중 |
| 환경부 | 하천관리 및 홍수예보 | 가뭄조사 및 모니터링 | 중 |
| 농림부 | 농가경영안정 | 재해대책비, 농업재해보험 | 하(보험성) |
| 해수부 | 항만개발 및 관리 | 재해안전항만구축 | **상** |
| 해수부 | 어업인소득안정지원 | 양식어업재해보험 | 하 |

### 0-2. 슬라이스 정의 (Cypher 패턴)

```cypher
// v1.3 disaster recovery slice = 시공형 자연재해 복구 사업
MATCH (p:Program)-[:HAS_ACTIVITY]->(u:Activity)-[:HAS_SUB]->(s:Activity {level:'세부사업'})
WHERE
  // 부처 화이트리스트
  exists((p)-[:ADMINISTERED_BY]->(:Ministry {org_code:$code})
         WHERE $code IN ['1400000','1741000','1480000','1543000','1192000']) // 산림청·행안부·환경부·농림부·해수부
  AND
  // 시공형 키워드 + R&D·보험·정보화 제외
  (s.name =~ '.*(복구|복원|조림|사방|숲가꾸기|임도|재해대책|재해위험지역정비|항만구축|수문조사|홍수예보).*'
   AND NOT s.name =~ '.*(R&D|연구개발|보험|정보화|모니터링|예보).*')
SET s.slice = 'disaster_recovery_v1_3'
RETURN s.activity_code, s.name, p.program_code;
```

### 0-3. 슬라이스 시계열

`activity_snapshot.disaster_slice_flag` 컬럼을 추가하고 회계연도별로 재평가하여
사업명 개정·통폐합으로 인한 슬라이스 이탈을 추적한다.

## 1. 신규 노드 (v1.3)

### 1-1. `DisasterEvent` — 재해 사건

자연재해 발생을 사건 단위로 모델링하여 복구 계약과 시간/공간 인접성으로 결합한다.

| 키 | `event_id` (PK) |
|----|------------------|
| 핵심 속성 | `kind`(산불/풍수해/산사태/지진/가뭄/태풍/대설), `start_date`, `end_date`, `region_codes`(법정동코드 리스트), `damage_area_ha`, `damage_amount_million`, `declared_disaster_zone`(특별재난지역 선포 여부), `source` |
| 선택 속성 | `casualties`, `evacuees`, `weather_advisory_id` |
| 데이터 출처 | 산림청 산불통계, 행안부 재난연감, 기상청, 자연재해정보 NDMS |

### 1-2. `RecoverySite` — 복구 시공지

피해지의 행정구역·면적·시공 유형을 식별 단위로 사용한다.

| 키 | `site_id` (PK) |
|----|------------------|
| 핵심 속성 | `region_code`(법정동), `lat_lon`(중심좌표), `area_ha`, `restoration_type`(복구조림/사방/임도/하천복원/항만보강), `severity`(전소/일부소실 등), `pre_existing_use` |
| 선택 속성 | `geom`(PostGIS), `parent_event_id` |
| 데이터 출처 | 산림청 산불피해지 GIS, 위성영상(Sentinel-2 NDVI), 지자체 피해조사서 |

### 1-3. `RestorationOutcome` — 시공 사후평가

활착률·하자보수 이력 등 결과물을 별도 노드로 보존하여 시계열 추적 가능하게 한다.

| 키 | `(site_id, fiscal_year, t_plus_n)` (복합 PK) |
|----|----------------------------------------------|
| 핵심 속성 | `t_plus_n`(시공 후 N년차: 1/3/5), `survival_rate`(활착률 %), `defect_count`, `defect_repair_cost_million`, `monitor_method`(현장조사/위성NDVI/드론), `data_source_doc` |
| 임계 규칙 | t+3 활착률 60% 미만 → `RiskFlag(low_survival)` 자동 생성 |
| 데이터 출처 | 국립산림과학원 사후모니터링, 위성영상 분석, 감사원 감사보고서 |

### 1-4. `Permit` (옵션) — 시공 자격·등록정보

자격증 대여 의혹 검증을 위해 산림기술자·산림사업법인 등록을 별도 노드로 보존.

| 키 | `permit_id` |
|----|--------------|
| 핵심 속성 | `permit_type`(산림기술자/산림사업법인/건설업등록증), `holder_business_no`, `issue_date`, `expire_date`, `cert_number` |
| 데이터 출처 | 한국산림기술인협회 등록부, 산림사업법인 등록 데이터(산림청 공시) |

## 2. 신규 엣지 (v1.3)

| 엣지 | 시작 → 끝 | 핵심 속성 | 의미 |
|------|----------|----------|------|
| `RECOVERY_OF` | RecoverySite → DisasterEvent | - | 복구지의 원인 재해 |
| `RESTORED_BY` | RecoverySite → Activity(level=세부) | `valid_year`, `contract_amount_million`, `area_ha` | 복구지가 어느 사업·연도로 시공되었나 |
| `SITE_OUTCOME` | RecoverySite → RestorationOutcome | `t_plus_n` | 사후평가 시계열 |
| `WORKED_ON` | Contractor → RecoverySite | `contract_id`, `start_date`, `end_date`, `subcontract_chain` | 시공자–시공지 연결 |
| `HOLDS_PERMIT` | Contractor → Permit | `valid_year` | 자격증 보유. 동일 Permit이 다수 Contractor에 연결 시 자격증 대여 신호 |
| `OCCURRED_NEAR` | DisasterEvent → DisasterEvent | `temporal_overlap_days`, `spatial_distance_km` | 동일 권역 연쇄재해 추적 |

## 3. 신규 RiskFlag 룰 (5종 → 10종으로 확장)

v1.2의 5종(self_dealing / unit_price_outlier / concentration_high / low_competition /
execution_delay)에 더해 재해복구 슬라이스 전용 5종을 추가한다.

| flag_type | severity 산정 | 검출 룰 |
|-----------|---------------|---------|
| `meottugi_firm` (메뚜기 법인) | high if est_date - event_date < 90일 AND area_won_ratio > 0.3 | 재해 발생 90일 내 설립 + 해당 권역 수주 비중 30%↑ |
| `permit_lending` (자격증 대여) | high if shared_holders ≥ 2 AND firm_age < 1 yr | 동일 산림기술자가 2개 이상 신생법인 등재 |
| `low_survival` (활착률 저하) | high if survival_rate(t+3) < 60% | 시공 후 3년차 활착률 60% 미만 |
| `consortium_repeat` (담합 의심 컨소시엄) | medium if same_pair_count > 3 | 동일 2개 법인이 4회 이상 공동수급 |
| `post_disaster_setup` (재해 후 신설 집중수주) | medium if regional_disaster_share > 0.5 | 재해 직후 6개월 내 설립 법인이 권역 수주의 50%↑ |

각 룰은 `sql/09_disaster_recovery.sql`의 `risk_rule_disaster_v1_3` 함수 묶음으로 구현.

## 4. 데이터 출처·적재 매핑

| 노드/엣지 | 데이터 출처 | API/파일 | 갱신주기 |
|-----------|-------------|----------|----------|
| `DisasterEvent` (산불) | 산림청 산불통계 OpenAPI | `forest.go.kr` 산불통계연보 | 월 |
| `DisasterEvent` (풍수해/산사태) | 행안부 재난연감 | NDMS 자연재해정보 | 분기 |
| `RecoverySite` (산림) | 산림공간정보서비스 (FGIS) | shapefile | 분기 |
| `Permit` | 산림사업법인 등록부 | 산림청 공시 | 반기 |
| `Transaction` (stage 4) | 나라장터 G2B OpenAPI | `g2b.go.kr` 입찰·계약 | 일 |
| `Contractor` 메타 | 국세청 사업자등록 + 한국기업데이터 | KED API or NICE | 분기 |
| `Transaction` (stage 1) | e나라도움 보조사업자 | API or CSV export | 월 |
| `Transaction` (stage 2,3) | 지방재정365 광역·기초예산 | `lofin.mois.go.kr` | 월 |
| `RestorationOutcome` | 국립산림과학원 모니터링 보고서 + Sentinel-2 NDVI | 보고서 PDF + COG | 연 |

### 4-1. 키 매핑

- `DisasterEvent.event_id`: `D-{kind_2char}-{YYYYMMDD}-{region_code_top5}-{seq}` 예: `D-WF-20260301-47730-01`
- `RecoverySite.site_id`: `S-{event_id}-{seq_3dig}`
- `Contractor.business_no`: 사업자등록번호(10자리, `-` 제거)
- `Activity.activity_code`: BIZ_ID(8자리) 그대로 사용

## 5. 슬라이스 머터리얼라이즈드 뷰

```sql
-- sql/09_disaster_recovery.sql 발췌
CREATE MATERIALIZED VIEW mv_disaster_recovery_slice AS
SELECT
    a.activity_code,
    a.name,
    a.fiscal_year,
    p.program_code,
    p.name AS program_name,
    m.org_code,
    m.name AS ministry_name,
    e.evl_grade,
    e.evl_system,
    coalesce(c.contract_count, 0) AS contract_count,
    coalesce(c.total_amount_million, 0) AS contract_amount_million,
    coalesce(c.new_firm_share, 0) AS new_firm_share_lt_1yr,
    coalesce(c.hhi, 0) AS contract_hhi,
    coalesce(o.avg_survival_t3, NULL) AS survival_t3
FROM activity_snapshot a
JOIN program_snapshot p USING (program_code, fiscal_year)
JOIN ministry m ON p.org_code = m.org_code
LEFT JOIN evaluation_result e ON e.activity_code = a.activity_code AND e.evl_year = a.fiscal_year
LEFT JOIN v_contract_agg c ON c.activity_code = a.activity_code AND c.fiscal_year = a.fiscal_year
LEFT JOIN v_outcome_agg o ON o.activity_code = a.activity_code
WHERE a.disaster_slice_flag = TRUE
WITH NO DATA;

CREATE INDEX ON mv_disaster_recovery_slice (ministry_name, fiscal_year);
CREATE INDEX ON mv_disaster_recovery_slice (activity_code, fiscal_year);
```

## 6. 핵심 분석 쿼리 (Cypher)

### 6-1. "메뚜기 법인" 검출

```cypher
// 산불 발생 90일 내 설립된 법인이 동일 권역 수주의 30%↑를 차지
MATCH (e:DisasterEvent {kind:'산불'})<-[:RECOVERY_OF]-(s:RecoverySite)
MATCH (s)<-[:WORKED_ON]-(c:Contractor)
WHERE c.establish_date >= e.start_date - duration({days: -90})
  AND c.establish_date <= e.start_date + duration({days: 90})
WITH e, c, count(distinct s) AS sites_won
MATCH (e)<-[:RECOVERY_OF]-(s2:RecoverySite)<-[:WORKED_ON]-(:Contractor)
WITH e, c, sites_won, count(distinct s2) AS total_sites
WHERE 1.0 * sites_won / total_sites > 0.3
RETURN e.event_id, c.business_no, c.name, sites_won, total_sites,
       1.0 * sites_won / total_sites AS dominance;
```

### 6-2. 평가등급 vs 시공품질 괴리 (KG-슬라이스 핵심 KPI)

```cypher
// 평가체계에서 "우수/양호" 받았지만 활착률 60% 미만인 사업
MATCH (a:Activity)-[r:EVALUATED_AS]->(g)
WHERE r.valid_year >= 2022
  AND a.disaster_slice_flag = true
  AND r.grade IN ['매우우수','우수','양호']
MATCH (s:RecoverySite)-[:RESTORED_BY]->(a)
MATCH (s)-[:SITE_OUTCOME]->(o:RestorationOutcome {t_plus_n: 3})
WITH a.activity_code AS biz, a.name AS biz_name,
     r.valid_year AS yr, r.grade AS grade,
     avg(o.survival_rate) AS avg_surv
WHERE avg_surv < 60
RETURN biz, biz_name, yr, grade, avg_surv
ORDER BY avg_surv ASC;
```

### 6-3. 자격증 대여 네트워크

```cypher
// 동일 산림기술자가 2개 이상 신생법인에 등재된 사례
MATCH (c1:Contractor)-[:HOLDS_PERMIT]->(p:Permit)<-[:HOLDS_PERMIT]-(c2:Contractor)
WHERE c1 <> c2
  AND c1.establish_date >= date('2024-01-01')
  AND c2.establish_date >= date('2024-01-01')
  AND p.permit_type = '산림기술자'
RETURN p.cert_number, collect(distinct c1.business_no) AS firms,
       count(distinct c1) AS n_firms
ORDER BY n_firms DESC;
```

### 6-4. 부처 횡단 비교 — 평가등급 × 위험플래그 매트릭스

```cypher
MATCH (a:Activity {disaster_slice_flag: true})
OPTIONAL MATCH (a)<-[:HAS_ACTIVITY*..2]-(:Program)-[:ADMINISTERED_BY]->(m:Ministry)
OPTIONAL MATCH (a)<-[:FLAGGED]-(rf:RiskFlag)
OPTIONAL MATCH (a)-[r:EVALUATED_AS]->()
RETURN m.name AS 부처, r.valid_year AS yr,
       count(distinct a) AS 사업수,
       count(distinct rf) AS 위험플래그수,
       avg(case when r.grade in ['매우우수','우수','양호'] then 1 else 0 end) AS 양호이상_비율
ORDER BY 부처, yr;
```

## 7. 일반화 — 산불 외 재해 유형으로 확장

| 재해 유형 | 적용 검증 룰 | 새로운 도메인 노드 |
|-----------|---------------|---------------------|
| 풍수해(홍수) | meottugi_firm, consortium_repeat | `Levee` (제방), `WaterGauge` (수문조사시설) |
| 산사태 | meottugi_firm, low_survival(사면녹화) | `SlopeUnit` (사면) |
| 태풍 | post_disaster_setup | `HarborStructure` (방파제·접안시설) |
| 가뭄 | (시공 비중 낮음 — 모니터링·R&D 위주) | `WaterReserve` |
| 지진 | unit_price_outlier (긴급보강 단가 이상치) | `RetrofitTarget` (내진보강 대상 시설) |

핵심은 동일한 **5종 재해복구 위험룰(§3)**이 재해 유형과 무관하게 적용 가능하다는
점이다. 단지 시공 단위(`RecoverySite`의 하위 타입)만 재해별로 특화한다.

## 8. 단계별 구축 로드맵

| 단계 | 산출물 | 우선순위 |
|------|--------|----------|
| Phase 1 (4주) | `sql/09_disaster_recovery.sql` 스키마 + AGE 라벨 + `mv_disaster_recovery_slice` MV | P0 |
| Phase 2 (3주) | 산림청 산불(`DisasterEvent`) 적재 + 평가결과 link + 슬라이스 식별 | P0 |
| Phase 3 (4주) | G2B 계약 적재(`Transaction stage4`), `Contractor` 정합화 | P0 |
| Phase 4 (3주) | 5종 재해복구 RiskFlag 자동탐지 함수 | P1 |
| Phase 5 (2주) | 위성 NDVI 기반 `RestorationOutcome.survival_rate` 1차 추정 | P1 |
| Phase 6 (3주) | 풍수해·산사태로 일반화 (행안부·환경부 슬라이스 추가) | P2 |
| Phase 7 (2주) | webapp 대시보드에 슬라이스 뷰 추가, 평가 vs 위험플래그 매트릭스 | P2 |

## 9. v1.3 → v2 후속 과제

- 위성영상(Sentinel-2/PlanetScope) 기반 활착률 자동 추정 모델
- 산림조합 임원진–시공업체 대표 인적 네트워크 수동 시드 + LLM 보강
- 공정거래위원회 입찰담합 조사이력 cross-walk
- 감사원 감사보고서 NLP로 `RiskFlag.audit_referenced=true` 부착
