# supabase-functions

Supabase Edge Functions for AutoPro business systems.

## Rules
1. One function per folder. Folder name = function name.
2. Only add a function when we're actively working on it.
3. Edit locally, commit, THEN deploy via Supabase MCP.
4. New functions use prefix: sla_, bwhc_, gv_, sys_, voice_, assist_
5. Existing functions keep their current names.

## Deploy
```
Supabase MCP → deploy_edge_function
```

## Structure
```
supabase-functions/
├── function-name/
│   └── index.ts
├── another-function/
│   └── index.ts
└── .gitignore
```
