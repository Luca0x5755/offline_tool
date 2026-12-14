## 分流判準

- **規格**：預設放本機議題。放遠端議題只有兩種情況：使用者對 `/to-spec` 帶 `remote`，或預期要多個 PR、經使用者確認。
- **票**：一律放本機議題，規格在遠端也一樣；`/wayfinder` 的決策票除外。
- **驗收議題**：只在使用者對 `/to-spec` 帶 `acceptance` 時建立，放遠端議題。
- 固定放遠端議題：`/triage` 的外來議題、`/wayfinder` 的 map 與決策票、`audit-truth` 的漂移票。
- 本機議題做不完時，規格升級成帶交付段清單的遠端議題：目前分支的工作列為交付段 1，未完成票的內容併入後續交付段，同一次 commit 以 `git rm` 刪除本機規格與剩餘的票。不設遠端轉本機的反向流程。
- 沒有遠端時，一切放本機議題。

### 交付段

遠端議題上的規格，正文帶 `## 交付段` 清單：一項是一個 PR 要交付的範圍，清單順序即交付順序，不打勾。

- `/to-tickets` 一次只把一個交付段切成本機議題的票：清單中第一個還沒有已合併 PR 引用的交付段。
- 從交付段切出的票，`## Context` 第一行寫 `Spec: #<規格編號>（交付段 N）`。
- 該段的 PR 與 commit 訊息：清單最後一段、且該段的票全部完成，寫關閉引用；其餘寫 §遠端 記錄的非關閉引用加 `（交付段 N）`。
- `Blocked by` 只連同一個交付段的票；交付段之間的先後由清單順序表達。

## 本機

- **位置**：`docs/issues/ISSUE-NNN-<slug>.md`，一個議題一檔，議題本文就是檔案內容。
- **編號**：`NNN` 三位數，取 `docs/issues/` 現有最大編號 + 1（沒有檔案時從 001 開始）。
- **建立**：用 Write 寫入新檔，再照 `/git-commit` 提交。
- **列出未完成議題**：`ls docs/issues/`
- **阻擋關係**：在本文寫一行 `Blocked by: ISSUE-NNN`。
- **生命週期**：本機議題只活在一個分支上；做完時刪除檔案（`/implement` 負責）。`issues-check` 在 PR 擋下淨增加 `docs/issues/` 檔案的合併。

## 遠端

- **主機**：GitHub Issues，repo `Luca0x5755/offline_tool`（`gh` CLI）。
- **建立**：`gh issue create --title "<標題>" --body-file <檔案>`
- **列出未完成議題**：`gh issue list --state open`
- **阻擋關係**：在本文寫一行 `Blocked by #N`。
- **本文位置**：議題本文存在 GitHub 上。
- **非關閉引用**：`Refs #N`（PR 引用議題但合併時不關閉）。依 GitHub 文件推得：不含 closing keyword 的引用不會關閉議題；未驗證。
