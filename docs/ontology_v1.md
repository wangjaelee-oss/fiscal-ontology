# Ontology v1.1 — 중앙정부 재정사업별 설명서 지식그래프 (문화관광 분야 MVP)

본 문서는 `fiscal-ontology` 스킬(NABO·FIS·행안부 30개 공식문서 기반)을
**재정사업별 설명서 단위**의 그래프로 구체화한 스키마이다.
모든 노드/엣지에 `valid_year` 시계열 속성을 부여해 회계연도별 스냅샷을 보존한다.

## 0. 기능별 분류 6레벨 위계 (v1.1)

```
분야(Sector, FLD)        ──  16개,  예) 060 문화및관광
  └ 부문(Subsector, SECT) ──  5개,   예) 062 관광
     └ 프로그램(Program, PGM)         예) "관광진흥기반확충"
        └ 단위사업(UnitActivity, ACTV) 예) "광역관광자원개발"
           └ 세부사업(DetailActivity, SAY) 예) "광역권 관광개발(자율)"  ← BIZ_ID 단위
              └ 내역사업(Detail, NRG)      예) "강진 다산초당 권역 관광자원화"  ← 본 v1.1 신규
```

> **중요**: 분야~세부사업(BIZ_ID)까지는 열린재정 OpenAPI/AJAX의 `selectSactvMainList`
> 응답에 정형 row로 노출되지만, **내역사업(NRG)은 재정사업설명서 PDF/HWP 본문 안의
> "사업 내용" 섹션에서만 추출 가능**하다. 따라서 내역사업 적재는 LLM 추출 단계에서
> 시작되며, 본 v1.1은 BBS 수동 업로드 → LLM 추출의 산출물을 그래프로 적재한다.

내역사업이 분석에 결정적인 이유:
- 동일 BIZ_ID(세부사업) 안에 정책 목적이 다른 여러 내역(예: 인건비·운영비·사업비·자본지출)이 묶여 있어 효율성 분석 시 개별 정책효과가 가려진다
- 내역 단위에서야 비로소 **수혜자 유형이 구분**된다(예: 같은 세부사업 안에 "지자체 매칭" 내역 + "민간단체 직접지원" 내역 공존)
- **공모형 vs 직접 vs 출연** 구분도 내역 레벨에서 명확해짐 (세부사업은 혼합 가능)
- 결산·실집행률 차이가 내역 간 큼 → 효율성 percentile rank가 의미를 갖는 단위

## 1. 노드 (Nodes)

| 라벨 | 키 | 핵심 속성 | 비고 |
|------|----|--------|------|
| `Program` | `program_code` | `name`, `program_type`(직접·보조·출연·공모·포뮬러), `사업기간_시작`, `사업기간_종료`, `예비타당성여부`, `평가등급` | 프로그램 단위 (§6 세출 체계 최상위 사업) |
| `Activity` | `activity_code` | `name`, `level`(단위·세부·내역), `parent_activity_code`, `description`, `amount_million_krw` | 단위·세부·내역사업 (자기참조 트리) |
| `Ministry` | `org_code` | `name`, `parent_org_code`, `org_type`(부·청·위원회) | 조직코드 표준 (행안부) |
| `Account` | `account_code` | `name`, `kind`(일반·특별·기업·기타) | §2 회계 |
| `Fund` | `fund_code` | `name`, `kind`(사업성·사회보험성·계정성·금융성) | §2 기금 |
| `Sector` | `sector_code` | `name` | §6 16개 분야 (`080` 문화및관광) |
| `Subsector` | `subsector_code` | `name`, `parent_sector_code` | 분야 내 부문 |
| `KPI` | `(program_code, kpi_seq)` | `name`, `type`(산출·결과·효과), `target`, `actual`, `unit` | §11 성과지표 |
| `Beneficiary` | `code` | `name`, `category`(개인·기업·지자체·대학·법인·단체) | §10 보조금 최종수혜자 유형 |
| `Deliverer` | `code` | `name`, `level`(중앙·광역·기초·민간위탁) | §10 전달체계 |
| `LegalBasis` | `(law_id, article)` | `law_name`, `article_no`, `effective_date` | §22 법령조문 |
| `Project` | `project_code` | `name`, `is_competitive`(공모여부), `매칭비율`, `자격요건_text` | 공모형 보조사업·국비공모사업 |

> **핵심 결정 속성** (분석에서 결정적 역할):
> `program_type`, `매칭비율`, `사업기간`, `예비타당성여부`, `평가등급`, `예산구분`(본예산/추경/결산)

## 2. 엣지 (Edges)

| 엣지 | 시작 → 끝 | 속성 | 의미 |
|------|----------|------|------|
| `ADMINISTERED_BY` | Program → Ministry | `valid_year` | 소관부처 |
| `HAS_ACTIVITY` | Program → Activity(level=단위) | - | 사업 1차 계층 |
| `HAS_SUB` | Activity(상위) → Activity(하위) | `level_to`(세부·내역) | 단위→세부, 세부→내역 자기참조 |
| `BELONGS_TO_SECTOR` | Program → Sector / Subsector | `valid_year` | 분야·부문 분류 |
| `FUNDED_BY` | (Program \| Activity) → Account / Fund | `valid_year`, `예산구분`, `예산액`, `결산액`, `집행률`, `이월액`, `불용액` | 재원 흐름. **v1.1: 내역사업도 직접 FUNDED_BY 가능** |
| `MEASURED_BY` | (Program \| Activity) → KPI | `valid_year`, `weight` | 성과지표. v1.1부터 내역사업도 자체 KPI 보유 가능 |
| `BENEFITS` | (Program \| Activity) → Beneficiary | `valid_year`, `규모`(인원·건수·억원), `방식` | 수혜자. **v1.1: 내역사업 단위 수혜자 매핑이 분석 핵심** |
| `DELIVERED_VIA` | (Program \| Activity) → Deliverer | `valid_year`, `step_no`, `법적근거` | 전달체계. 내역별로 다를 수 있음 |
| `GROUNDED_IN` | Program → LegalBasis | `valid_year` | 추진 법령 근거 |
| `MATCHED_BY` | Program → Deliverer(지자체 등) | `매칭비율` | 지방비 매칭 |
| `PARTICIPATES_IN` | Project → Program | - | 공모사업 ↔ 모(母)프로그램 |
| `EVALUATED_AS` | Program → (등급) | `valid_year`, `평가종류`(자율·심층·메타) | §11 평가 결과 |

## 3. 문화관광 분야 특화 매핑

### 3-1. 주요 소관 부처/청
| 조직 | 조직코드(예시) | 비고 |
|------|--------------|------|
| 문화체육관광부 | `1371000` | 본부 (분야 주관) |
| 국가유산청 | `1550000` | 舊 문화재청 (2024.5 명칭변경) |
| 국립중앙박물관 | `1371196` | 책임운영기관 |
| 문화재청 산하 (각 궁·능 관리소 등) | - | 책임운영기관 다수 |

### 3-2. 주요 산하 공공기관·전달체계
| 기관 | 유형 | 역할 |
|------|------|------|
| 한국관광공사 (KTO) | 위탁집행형 준정부기관 | 관광사업 전달 |
| 한국콘텐츠진흥원 (KOCCA) | 위탁집행형 준정부기관 | 콘텐츠산업 진흥 |
| 영화진흥위원회 (KOFIC) | 기타공공기관 | 영화산업 지원 |
| 예술경영지원센터 | 기타공공기관 | 예술시장 진흥 |
| 한국문화예술위원회 (ARKO) | 기타공공기관 | 문화예술 지원 |
| 한국문학번역원 | 기타공공기관 | 문학 해외진출 |
| 한국출판문화산업진흥원 | 기타공공기관 | 출판산업 |
| 국립국어원 | 책임운영기관 | 한국어 |
| 한국체육산업개발 | - | 체육시설 |

### 3-3. 분야 내 주요 부문 (Subsector) 분류 가이드
- 문화예술 (전시·공연·문학·미술·전통예술)
- 문화산업·콘텐츠 (영화·게임·만화·음악·방송영상)
- 관광 (국내관광·국제관광·관광인프라)
- 체육 (생활체육·전문체육·국제대회)
- 국가유산 (지정문화재·매장유산·세계유산)
- 종교·민족문화

### 3-4. 회계·기금 매핑
- 문화관광 분야 사업은 **일반회계**가 다수이나 다음 기금이 핵심 재원으로 작동:
  - 관광진흥개발기금 (관광공사 운용)
  - 문화예술진흥기금 (ARKO 운용)
  - 영화발전기금 (KOFIC 운용)
  - 언론진흥기금 (한국언론진흥재단)
  - 국민체육진흥기금 (국민체육진흥공단)
  - 지역신문발전기금
- → 그래프에서 `Fund` 노드와 `Program -[FUNDED_BY]-> Fund` 엣지로 표현

## 4. 분야 코드 주의사항

`§6 세출 체계`의 16개 분야 분류와 열린재정/dBrain의 분야코드는
**분야 명칭은 같지만 코드 체계가 다를 수 있다**. v1에서는:
- `Sector.name` 을 정합 키로 사용 (`"문화및관광"`)
- 코드는 `sector_code` 속성에 보존하되 데이터 출처별 alias 테이블로 정규화

→ 적재 시 `seed_codes.sql` 의 분야 코드표로 cross-walk.

## 5. 시계열·스냅샷 모델

```
program_snapshot(program_code, fiscal_year)            ← PRIMARY KEY (세부사업 BIZ_ID)
activity_snapshot(activity_code, fiscal_year)          ← 내역사업까지 동일 패턴
├── 노드 속성 변동: 사업명, 평가등급
├── 엣지 변동: FUNDED_BY 금액(예산·결산·집행률)
└── KPI 변동: 목표·실적
```

질의 예: 

**(a) 세부사업 시계열**
```cypher
MATCH (p:Program {program_code:$c})-[r:FUNDED_BY]->(a)
WHERE r.valid_year IN [2024,2025,2026]
RETURN r.valid_year, sum(r.amount_million_krw)
```

**(b) 내역사업까지 드릴다운**
```cypher
MATCH (p:Program {program_code:$c})-[:HAS_ACTIVITY]->(u:Activity {level:'단위사업'})
      -[:HAS_SUB]->(s:Activity {level:'세부사업'})
      -[:HAS_SUB]->(n:Activity {level:'내역사업'})
RETURN n.name, n.amount_million_krw, n.description
ORDER BY n.amount_million_krw DESC
```

**(c) 내역 단위 수혜자 추적**
```cypher
MATCH (n:Activity {level:'내역사업'})-[:BENEFITS]->(b:Beneficiary)
WHERE n.fiscal_year=2026
RETURN b.category, count(*) AS n_details, sum(n.amount_million_krw) AS sum_amt
```

## 6. 추출 시 결정적 검증 규칙

LLM이 뽑은 노드/엣지는 다음 검증을 통과해야 적재한다.

| 검증 | 기준 | 실패 시 |
|------|------|--------|
| 부처 코드 정합성 | OFFC_CD(3자리) EXACT MATCH | 적재 보류, 매뉴얼 큐 |
| 회계기금 코드 | 디브레인 89개 코드표 EXACT MATCH | 적재 보류 |
| 분야 명칭 | "문화및관광" 등 16분야 명칭 EXACT | 적재 보류 |
| 예산액 | OpenAPI 시계열(세부사업 단위)과 ±0% 일치 | 불일치 시 OpenAPI 우선, 차이 로그 |
| **내역사업 합계 정합성** | **Σ(내역) = 세부사업 본예산 ± 1% 허용** | 차이 ≥ 1% 시 보류, 차이 ≥ 5% 시 추출 재시도 |
| KPI 목표·실적 | 부호·단위 일관 (전년 대비 100배 차이 자동 알람) | 보류 |
| 매칭비율 | 0~100 범위 | 보류 |
| 내역사업 부모 일관성 | parent_activity_code 가 적재된 세부사업과 매치 | 적재 보류 |

## 7. v1 → v2 확장 계획

- v1.5: NABO 평가자료·국가재정운용계획 cross-walk
- v2.0: 결산·실집행 시계열 추가, 자율평가/심층평가 결과 학습
- v2.5: 지방재정365 연계로 국고보조금 → 지자체 보조사업 → 기초 → 최종수혜자 4단 추적


## 6. 사업 분할 유형 (split_type, v1.5)

### 배경

같은 부처 안에서 같은 사업명으로 여러 개의 사업코드가 존재하는 경우가 있다.
이는 **법적·회계적 요구**에서 비롯된 정상 운영일 수도 있고, **단순 행정 분할**일 수도 있다.
중복·통폐합 분석 시 두 경우를 구분하지 않으면 정책 오류를 일으킨다.

### 분할 유형 분류

| split_type | 설명 | 예시 | 통폐합 검토 |
|---|---|---|---|
| `regional_account` | 행정구역별 별도계정 (제주·세종 등) | "지역특화산업육성", "지역특화산업육성(제주)", "지역특화산업육성(세종)" | ❌ **불가** — 제주특별법·세종시법상 별도계정 보장 |
| `accounting_method` | 회계 형태별 분할 (총액인건비 대상/비대상, 일반/특별회계) | "기본경비(소상공인정책관)", "기본경비(소상공인정책관-총액)" | △ 검토 가능 (행정 통합 시) |
| `funding_mechanism` | 재원 유형별 분할 (직접+융자, 출자+보조 등) | "다가구매입임대출자", "다가구매입임대(융자)" | △ 검토 가능 (정책 의도 따라) |
| `pseudo_duplicate` | 단순 행정 분할 (사업코드만 다른 동일 사업) | 같은 사업이 부서 이전·조직개편으로 코드 분리됨 | ✅ 통폐합 검토 |
| `policy_split` | 정책 의도 분리 (수혜자·채널·단계 명확히 다름) | "독립유공자등발굴포상" vs "독립유공자등자료수집관리" | ❌ 불가 (정상) |

### 자동 라벨링 규칙

```python
def classify_split(name: str) -> str:
    # 행정구역 별도계정 — 통폐합 절대 금지
    if re.search(r'\((제주|세종|광주|대전|대구|부산|울산|인천)\)', name):
        return 'regional_account'

    # 회계 분할
    if re.search(r'\((총액인건비|총액|비총액|일반회계|특별회계|기금)', name):
        return 'accounting_method'

    # 재원 유형
    if re.search(r'\((융자|출자|보조|출연|직접)\)', name):
        return 'funding_mechanism'

    # 자율/부처 단위 분할
    if re.search(r'\((자율|일반|중앙|국가|부처)\)', name):
        return 'policy_split'

    return None  # 명시적 분할 표기 없음
```

### 중복 분석 시 적용

```sql
-- 통폐합 후보는 pseudo_duplicate 또는 split_type 미정만 허용
WHERE COALESCE(p1.split_type, '') NOT IN ('regional_account', 'policy_split')
  AND COALESCE(p2.split_type, '') NOT IN ('regional_account', 'policy_split')
```

### 사례

- ✅ **올바른 분리**: 농림부 "청년농업인영농정착지원" + (제주) + (세종) → `regional_account` 3건
  → 통폐합 권고 X. 제주특별자치도/세종특별자치시는 농어촌 별도 정책 운영
- ⚠️ **검토 대상**: 중기부 "기본경비(소상공인정책관)" + "기본경비(소상공인정책관-총액)" → `accounting_method`
  → 총액인건비 대상/비대상 회계 처리 차이지만 통합 가능성 검토 가치
- ✅ **올바른 분리**: 국가보훈부 "독립유공자등발굴포상" + "독립유공자등자료수집관리" → `policy_split`
  → 발굴/포상 vs 자료수집은 다른 정책 단계

## 8. 자금흐름·계약자·이해상충 (v1.2, 2026-05-04)

본 절은 README의 '다음 단계 — 4단 추적(국→광역→기초→최종수혜자)'을 KG에 흡수하기 위한 노드·엣지 정의이다.
구현 산출물: `sql/08_v2_transaction_flow.sql`, `src/analysis/transaction_flow.py`,
`webapp/templates/v2_program_dashboard.html`. 설계 근거: `docs/v2_dashboard_integration.md`.

### 8-1. 신규 노드

| 라벨 | 키 | 핵심 속성 | 비고 |
|------|----|--------|------|
| `Transaction` | `(activity_code, fiscal_year, stage, seq)` | `from_party`, `to_party`, `amount_million`, `txn_date`, `flow_type`, `contract_type` | `stage`: 1=국고, 2=광역매칭, 3=기초매칭, 4=사업주체→계약자 |
| `Contractor` | `business_no` | `name`, `category`(시공·컨설팅·기자재·용역), `representative`, `address`, `establish_date`, `capital_million` | 나라장터 매칭. 비법인은 임시 ID(`BN-XXXXXXX`) |
| `PrimaryRecipient` | `entity_id` | `name`, `type`(마을회·영농조합·협동조합·지자체·민간단체·학교), `representative`, `address`, `business_no` | KG의 카테고리 `Beneficiary`와 분리 보존 |
| `RiskFlag` | `flag_id` | `flag_type`, `severity`, `subject_kind`, `subject_id`, `description`, `detection_rule`, `confidence` | 5종 룰: self_dealing / unit_price_outlier / concentration_high / low_competition / execution_delay |

### 8-2. 신규 엣지

| 엣지 | 시작 → 끝 | 핵심 속성 | 의미 |
|------|----------|----------|------|
| `HAS_TRANSACTION` | Activity → Transaction | `valid_year` | 사업의 거래 흐름 |
| `RECEIVED_BY` | Transaction → (Contractor∪PrimaryRecipient) | `amount_million`, `contract_type` | 자금 수령 주체 |
| `CONTRACTED_BY` | PrimaryRecipient → Contractor | `activity_code`, `amount_million`, `type` | 4단계 보조사업자 재계약 흐름 |
| `FLAGGED` | RiskFlag → (Activity∪Contractor∪PrimaryRecipient∪Transaction) | `severity`, `valid_year` | 위험플래그 부착 |
| `SAME_PRINCIPAL` | (Contractor∪PrimaryRecipient) ↔ (Contractor∪PrimaryRecipient) | `match_type`(rep_only/rep_addr/business_group/address_only), `confidence` | 동일 실소유주 의심 |

### 8-3. 자전거래 1홉 검출 (Cypher)

```cypher
MATCH (a:Activity {activity_code:$code})-[:HAS_TRANSACTION]->(t1:Transaction {stage:4})-[:RECEIVED_BY]->(c:Contractor)
MATCH (a)-[:HAS_TRANSACTION]->(t2:Transaction {stage:4})-[:RECEIVED_BY]->(p:PrimaryRecipient)
MATCH (c)-[:SAME_PRINCIPAL]-(p)
RETURN c.name, p.name, t1.amount_million, t2.amount_million;
```

### 8-4. 데이터 출처 매핑

| stage | 출처 | 키 매핑 |
|-------|------|---------|
| 1 (국고) | e나라도움 boj_program | `from_party='국고'`, `to_party=광역` |
| 2 (광역매칭) | 지방재정365 광역예산 | `from_party=광역`, `to_party=기초` |
| 3 (기초매칭) | 지방재정365 기초예산 | `from_party=기초`, `to_party=PrimaryRecipient.entity_id` |
| 4 (계약) | 나라장터 OpenAPI | `from_party=PrimaryRecipient.entity_id`, `to_party=Contractor.business_no`, `contract_type` |

실데이터 미확보 구간은 `data/synthetic/v2_rural_dev/v2_data.json` 합성치로 대체하며,
`transactions.src='synthetic_v2'`로 표기한다.

### 8-5. v1.1 → v1.2 이행 정합성

- `Activity` 라벨에 `level='세부사업'` 노드는 `Transaction.activity_code`의 외래 키 역할
- v1.1의 `BENEFITS`(카테고리)는 유지, v1.2의 `RECEIVED_BY → PrimaryRecipient`(실명)와 병존
- `program_evaluation_link.match_score` ≥ 0.7 사업에 한해 `RiskFlag.subject_kind='activity'` 자동 생성 후 환류
