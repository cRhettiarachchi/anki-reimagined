UPDATE cards
SET data = CASE
    WHEN ?1 = 0 THEN json_remove(iif(data = '', '{}', data), '$.arMark')
    ELSE json_set(iif(data = '', '{}', data), '$.arMark', ?1)
  END,
  mod = ?2,
  usn = ?3
WHERE id = ?4
  AND json_type(iif(data = '', '{}', data)) = 'object'
