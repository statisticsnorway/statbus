```sql
                      View "public.ident_check_function"
   Column    | Type | Collation | Nullable | Default | Storage  | Description 
-------------+------+-----------+----------+---------+----------+-------------
 name        | text | C         |          |         | extended | 
 description | text | C         |          |         | extended | 
View definition:
 SELECT format('%I.%I'::text, n.nspname, p.proname) AS name,
    obj_description(p.oid, 'pg_proc'::name) AS description
   FROM pg_proc p
     JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE p.prorettype = 'ident_check_result'::regtype::oid AND p.pronargs = 1 AND p.proargtypes[0] = 'text'::regtype::oid
  ORDER BY (format('%I.%I'::text, n.nspname, p.proname));
Options: security_invoker=on

```

**Comment:** Every check function an identifier type can choose: (value text) RETURNS public.ident_check_result, in any schema, with its COMMENT ON FUNCTION as description.
