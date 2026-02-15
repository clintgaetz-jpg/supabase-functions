# supabase-functions

Supabase Edge Functions and Database Functions for AutoPro business systems.

## Rules
1. One function per folder (edge) or one function per file (database).
2. Only add a function when we're actively working on it.
3. Edit locally, commit, THEN deploy via Supabase MCP.
4. New edge functions use prefix: sla_, bwhc_, gv_, sys_, voice_, assist_
5. Existing functions keep their current names.
6. **Database functions:** Save the current version FIRST, then make changes and commit again.
7. **Always ask before making changes** to any function.

## Deploy
```
Edge Functions:  Supabase MCP → deploy_edge_function
Database Functions:  Supabase MCP → apply_migration (or execute_sql for non-DDL)
```

## Structure
```
supabase-functions/
├── database/                    # PL/pgSQL database functions (.sql)
│   ├── process_inspection_response.sql
│   ├── wor_process_wo_response.sql
│   └── ...
├── edge-function-name/          # Edge functions (TypeScript)
│   └── index.ts
├── .gitignore
└── README.md
```
