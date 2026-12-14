# 領域文件

## 配置

- **single-context**：一份 `GLOSSARY.md` 與一個 `docs/adr/`，都在 repo 根目錄。
- **協作模式：shared**。單人 repo；技能寫出的所有檔案都提交，沒有 `.git/info/exclude` 項目。
- **程式註解語言**：繁體中文（記在 `CLAUDE.md`）。

只有自己的工具會讀的文件，沒有人會發現它過時；所以團隊該知道的事一律寫進提交的 `CLAUDE.md`／`AGENTS.md` 或 ADR，不讓私有檔變成團隊事實的影子副本。

## Capability 檔形狀

`docs/capabilities/<name>.md` 一個能力一檔，記錄系統**現在**做什麼；需求的來歷歸 PRD 與規格。`<name>` 是檔名主幹，也就是合訂本標題 `（能力：<name>）` 裡的名字。檔案依序由五部分組成：

1. **現況** — 開頭一段：這個能力現在做什麼。
2. **服務對象** — 誰用它、用來完成什麼。
3. **`## 規格章節`** — 合訂本裡每個帶本能力標記的標題各一行，格式 `` - `<合訂本路徑>` <標題全文去掉標記> ``，合訂本路徑是 `docs/03_architecture_design.md` 或 `docs/05_frontend_spec.md`。標題與這份清單雙向一致：任一方向缺漏，真相地圖檢查即報紅。專案既沒有 `docs/03_architecture_design.md` 也沒有 `docs/05_frontend_spec.md` 時，整節省略（選用）；省略後五部分算作四部分，其餘順序不變。
4. **`## Promises`** — 本能力的承諾，一行一個，格式 `<ID> — <行為>`。退役的承諾保留原行，改成 `<ID> — retired：<理由>`；ID 永不重發。行首的 `- ` 可有可無。合訂本只引用 ID，承諾內文只住這裡。
5. **`## 驗證`**（選用）— 驗證這個能力的測試或腳本，一行一個。

建立或修改 capability 檔的技能都照這個形狀寫，不另立格式。

## 現行文件與歷史文件

持久文件分兩類，每份只屬一類。

**現行文件**只寫專案此刻的狀態，代理讀它就是在讀現況：`GLOSSARY.md`、ADR（`docs/adr/`）、capability 檔（`docs/capabilities/`）、架構與前端合訂本（`docs/03_architecture_design.md`、`docs/05_frontend_spec.md`）、測試藍圖（`docs/test-blueprint.md`）、測試狀態（`docs/test-status.md`）、`CLAUDE.md`／`AGENTS.md`。

**歷史文件**記錄過去：git 歷史與 PR／MR 內文；決定的理由寫在 PR／MR 的〈設計決定〉。

本機議題、驗收案例、研究報告不在分類內。

現行文件不寫票號、議題編號、工作日期、遷移紀錄與教訓，也不寫「曾經 X 後改 Y」這類改動前後的敘述。

現行文件也不引用 commit 或 PR／MR 來交代理由；理由值得留，就寫成 ADR。ADR 不帶 `日期：` 行。

承諾 ID 與產品版本號不算歷史，可以留在現行文件裡。
