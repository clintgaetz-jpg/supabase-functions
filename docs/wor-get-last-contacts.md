# wor_get_last_contacts()

## Purpose
Batch lookup of most recent customer contact (call or SMS) for a set of work orders. Returns one result per WO with the most recent contact across all phone numbers.

## Signature
```sql
wor_get_last_contacts(p_wo_phones JSONB) RETURNS JSONB
```

## Input
JSON array of objects, each with `wo_number` and `phones[]` (E.164 format):
```json
[
  {"wo_number": "59633", "phones": ["+14035551234", "+14035555678"]},
  {"wo_number": "59624", "phones": ["+14035052544"]}
]
```

**Phone extraction:** Dashboard calls `extract_all_contact_phones(raw_json->'Contact')` on each WO to build the phones array. That function handles Protractor format → E.164 normalization via `normalize_phone()`.

## Output
```json
[
  {"wo_number": "59633", "last_contact": "2026-02-17T22:01:34Z", "type": "call", "direction": "inbound", "biz_days_since": 0, "badge": "green"},
  {"wo_number": "59624", "last_contact": null, "biz_days_since": null, "badge": "grey"}
]
```

## Badge Thresholds (business days, excludes Sat/Sun)
| Badge | Biz Days Since | Meaning |
|-------|---------------|--------|
| green | 0-2 | Recently contacted |
| yellow | 3 | Getting stale, should reach out |
| red | 4+ | Customer likely wondering |
| grey | null | No contact history found |

## Data Sources
- **Live_Call** — `external_number_norm` (E.164), `call_created_at`, `direction` (INBOUND/OUTBOUND)
- **messages** — `contact_phone_e164` (E.164), `created_at`, `direction` (inbound/outbound)

## Business Day Calculation
Uses `generate_series` excluding Saturday (DOW=6) and Sunday (DOW=0). Timezone-aware — converts to America/Edmonton before counting days. Does not account for statutory holidays.

## Dependencies
- `extract_all_contact_phones(contact_json JSONB) → TEXT[]` — extracts Phone1, Phone2, AdditionalPhones from Protractor Contact node
- `normalize_phone(phone TEXT) → TEXT` — strips formatting, returns E.164

## Usage Pattern
```
Dashboard loads open WOs → extracts phones per WO → builds JSON array → single RPC call → badge per WO
```

## Created
2026-02-17 | workorder_review area
