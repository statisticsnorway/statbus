```sql
                               View "public.activity_category_used"
    Column     |          Type          | Collation | Nullable | Default | Storage  | Description 
---------------+------------------------+-----------+----------+---------+----------+-------------
 standard_code | character varying(16)  |           |          |         | extended | 
 id            | integer                |           |          |         | plain    | 
 path          | ltree                  |           |          |         | extended | 
 parent_path   | ltree                  |           |          |         | extended | 
 code          | character varying      |           |          |         | extended | 
 label         | character varying      |           |          |         | extended | 
 name          | character varying(512) |           |          |         | extended | 
 description   | text                   |           |          |         | extended | 
View definition:
 SELECT acs.code AS standard_code,
    ac.id,
    ac.path,
    acp.path AS parent_path,
    ac.code,
    ac.label,
    ac.name,
    ac.description
   FROM activity_category ac
     JOIN activity_category_used_row u ON u.id = ac.id
     JOIN activity_category_standard acs ON ac.standard_id = acs.id
     LEFT JOIN activity_category acp ON ac.parent_id = acp.id
  WHERE acs.id = (( SELECT settings.activity_category_standard_id
           FROM settings)) AND ac.enabled
  ORDER BY ac.path;
Options: security_invoker=on

```

**Comment:** The activity_category rows units use, with their current names and codes from public.activity_category: what the search filter lists. Which rows are used is public.activity_category_used_row.
