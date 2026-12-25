# Change Log
This file contains all the notable changes done to the Ballerina PGVector package through the releases.

## [Unreleased]

### Fixed
- Table names containing uppercase SQL keywords are no longer altered (e.g. `team_SELECT_docs` was stored as
  `team__docs`). If your table is affected, rename it and its index before upgrading:
  ```sql
  ALTER TABLE team__docs RENAME TO team_select_docs;
  ALTER INDEX team__docs_embedding_idx RENAME TO team_select_docs_embedding_idx;
  ```
