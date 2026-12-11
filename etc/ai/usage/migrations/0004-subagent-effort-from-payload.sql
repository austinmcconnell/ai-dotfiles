-- Sets subagent_tasks.effort from the effort field of each row's stored raw_json. The writer
-- stored a literal null until the writer read .effort, so every existing row has null. A row
-- keeps its null when raw_json is NULL, is not valid JSON, has no task entry for its task_id,
-- or that entry has no text effort. Every lookup goes through the validated document, so a
-- malformed row cannot raise an error and wedge usage_db_init.
UPDATE subagent_tasks
SET effort = COALESCE(
    (SELECT NULLIF(json_extract(subagent_tasks.raw_json, t.fullkey || '.effort'), '')
     FROM json_each(
         CASE WHEN json_valid(subagent_tasks.raw_json) THEN subagent_tasks.raw_json END,
         '$.tasks') AS t
     WHERE json_extract(subagent_tasks.raw_json, t.fullkey || '.id') = subagent_tasks.task_id
         AND json_type(subagent_tasks.raw_json, t.fullkey || '.effort') = 'text'
     LIMIT 1),
    effort)
WHERE tool = 'claude-code' AND effort IS NULL AND raw_json IS NOT NULL;
