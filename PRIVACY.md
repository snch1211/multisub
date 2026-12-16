# MultiSub 隱私權政策

最後更新：2026 年 12 月 12 日

MultiSub 是 macOS 上的 Safari 延伸功能，在 Netflix 顯示雙語字幕與生字標註。這份文件說明 MultiSub 會處理哪些資料、資料會送到哪裡，以及你的選擇。

## 一句話版本

MultiSub 沒有帳號、沒有廣告，也沒有第三方分析追蹤。預設的 AI 引擎是「MultiSub 免費內建 AI」，但**在你按下「同意並啟用」之前，不會送出任何資料**（連裝置註冊與額度查詢都不會）。同意後，翻譯時會把正在觀看影片的字幕文字、Netflix 影片編號、目標語言，以及一組由隨機 UUID 算出的裝置代碼送往 MultiSub API 伺服器（`multisub-api.ncchen99.workers.dev`），由伺服器交給 AI 供應商產生翻譯並計算每日額度。不會要求登入。如果你希望完全離線，或直接連線至自己的 AI 服務，可隨時在 App 切換為「本機模型（MLX）」或自備 API Key（BYOK）。

## 會處理的資料

**Netflix 字幕文字。** 延伸功能讀取你正在看的影片字幕，用來顯示雙語字幕或標註生字。按「整理本集單字」時，會將該集的英文字幕交給 MultiSub App 整理成生詞本。

**免費內建 AI 的裝置代碼。** 為了維持每日免費額度公平運作（每日 6 點：影集 1 點、電影 2 點），MultiSub 第一次使用免費內建 AI 時會在這台 Mac 隨機產生一個 UUID，存在 macOS 鑰匙圈（App 與 Safari 延伸功能共用），再以 SHA-256 雜湊成 64 字元代碼送往伺服器。這個代碼**不使用任何硬體識別碼**，與你的身分無關；刪除鑰匙圈項目或重新安裝後就會換成新的代碼。伺服器回傳的簽章憑證（bearer token）也只存在鑰匙圈。累計字幕句數與預估 API 費用統計僅儲存在你的 Mac 共享資料夾（`hosted-state.json`，不含憑證）供你在「關於與支持」頁面檢視。

**MultiSub 伺服器保存什麼、保存多久。** 伺服器（Cloudflare Workers）為了計算額度與防止濫用，會以裝置代碼與「加鹽雜湊後的 IP」記錄當天的使用次數、字幕行數與 token 數；這些計數只保留當天，隔日起自動刪除。為了讓重看同一集不必重新翻譯，翻譯結果會以「字幕內容的雜湊值」為鍵快取最多 30 天，快取內容不含裝置代碼或 IP。Cloudflare 作為主機服務商，會依其政策產生一般的請求紀錄（例如 IP 位址與時間）。字幕文字會交給 AI 供應商（Google Gemini，故障時改用 Anthropic Claude）處理。

**設定與快取。** 字幕模式、語言、字幕樣式、翻譯結果快取（包含影集和集數名稱）和生詞本，都存在你的 Mac 上（Safari 延伸功能的儲存空間與 App 共享資料夾）。按「整理本集單字」時，該集英文字幕會暫存在共享資料夾，整理完成後刪除；失敗時會暫留供重試，按「移除」或超過一天後刪除。

翻譯快取可在 App「一般設定 › 進階：快取與維護」刪除，生詞本可在「生詞本」刪除，本機模型與 API Key 可在「一般設定 › 進階：自備 API Key 或本機模型」移除。macOS 刪除 App 時不會自動清除共享資料夾與鑰匙圈項目，若想完全清除，請先在 App 內刪除這些資料再移除 App。

**自備 API Key（BYOK）。** 如果你在進階設定選擇自備雲端 AI，API Key 儲存在 macOS 鑰匙圈，只會附在送往你所選 AI 服務的請求裡。Netflix 網頁無法存取，也不會送到 MultiSub 開發者或 MultiSub API 伺服器。（自行從原始碼建置、且未附鑰匙圈權限的版本，會改存在僅 MultiSub 可讀的共享資料夾；Mac App Store 版本一律使用鑰匙圈。）

## 什麼時候會連上網路

| 情況 | 連到哪裡 | 送出的內容 |
|---|---|---|
| 「Netflix 雙語字幕」模式 | 只連到 Netflix，取得原文與官方第二語言字幕檔 | 不送出其他資料 |
| 使用預設「MultiSub 免費內建 AI」（需先同意） | MultiSub API（`https://multisub-api.ncchen99.workers.dev`，由 Cloudflare Workers 託管，後端呼叫 Google Gemini／Anthropic Claude） | 隨機 UUID 雜湊後的裝置代碼（註冊與額度控管）、影片 ID、分批字幕文字與目標語言（僅用於即時翻譯、詞彙表、生字標註與生詞本整理；不與任何帳號綁定）。伺服器會看到你的 IP 位址，只以加鹽雜湊形式計算當日額度 |
| 展開「可下載的模型」或下載本機 MLX 模型 | Hugging Face（`huggingface.co`） | 查詢模型檔案大小與下載權重，不含字幕。已下載的模型直接由本機載入，完全離線 |
| 使用自備 API Key（BYOK，你自己選的） | 你選擇的服務：Anthropic、OpenAI、OpenRouter、Google Gemini，或你自訂的網址 | 分批字幕文字、對應的官方字幕參考（若有）與目標語言，以及你的 API Key。直接從你的 Mac 送達該服務，不經過 MultiSub 伺服器 |
| 檢查更新（僅 GitHub 直接下載版） | GitHub Releases 公開 API | 一般的 HTTP 請求（Mac App Store 版本不含自我更新器） |

自訂 API 網址必須使用 `https://`；`http://` 只允許本機位址（`localhost`、`127.0.0.1`、`[::1]`），以免 API Key 與字幕以明文傳送。

使用自備雲端 AI（BYOK）時，第一次針對某個服務按「儲存並測試」，App 會明確列出接收字幕的服務名稱（自訂網址會列出你填入的網址），經你同意後才會傳送字幕。未同意前不會送出任何字幕。這些服務的資料處理方式依其各自的隱私權政策：

- Anthropic：https://www.anthropic.com/legal/privacy
- OpenAI：https://openai.com/policies/privacy-policy
- OpenRouter：https://openrouter.ai/privacy
- Google：https://policies.google.com/privacy

若將 AI 引擎改為本機 MLX 模型，字幕處理全程在你的 Mac 離線完成，不會傳送任何字幕到網路。

## 不會做的事

- 不要求註冊帳號，不收集姓名、電子郵件或其他個人身分資訊
- 不使用廣告或第三方分析追蹤 SDK
- 不出售、分享或轉交你的資料給廣告商
- 不下載或儲存 Netflix 影片內容

## 兒童

MultiSub 不針對兒童設計，也不會刻意收集任何人的個人資料。

## 聯絡

有任何問題，請到 GitHub 開 issue：https://github.com/ncchen99/Multisub/issues

---

# MultiSub Privacy Policy

Last updated: December 12, 2026

MultiSub is a Safari extension for macOS that shows bilingual subtitles and word annotations on Netflix.

**In short:** MultiSub requires no account, contains no ads, and uses no third-party analytics SDKs. The default engine is the **Built-in Free Hosted AI** (`https://multisub-api.ncchen99.workers.dev`), but **nothing is sent until you press "Agree and enable"** (not even device registration or quota checks). After that, the subtitle lines being processed, the Netflix title ID, the target language and a device code derived from a random UUID are sent to the MultiSub server, which forwards the text to an AI provider and enforces the daily quota. If you prefer fully offline processing or your own API provider, you can switch at any time to an on-device MLX model or your own BYOK cloud API key.

**Data processed on your Mac:** subtitles of the video you are watching, your preferences, subtitle styles, translation caches (with show/episode titles), vocabulary lists, and local cumulative hosted AI usage stats (`hosted-state.json`). When you click "Organize this episode's words" (整理本集單字), the episode's English subtitles are staged in the shared App Group container until extraction completes (or kept briefly for Retry on failure). You can clear caches under General Settings → Advanced: Cache & Maintenance, delete word lists in Vocabulary, and remove models or API keys under General Settings → Advanced: BYOK or Local Models.

**Built-in Free Hosted AI & device code:** To enforce the daily free quota (6 credits: an episode costs 1, a movie 2), MultiSub generates a random UUID on first use, stores it in the macOS Keychain (shared by the app and the extension), and sends its SHA-256 hash to the server. **No hardware identifier is used**; deleting the Keychain item or reinstalling yields a new code. The signed bearer token the server returns is also kept only in the Keychain.

**What the MultiSub server keeps:** per-day counters (requests, lines, tokens) keyed by the device code and a salted hash of your IP address, kept for the current day only and deleted automatically afterwards; translation results cached by a hash of the subtitle content for up to 30 days (no device code or IP attached); and the ordinary request logs Cloudflare produces as the host. Subtitle text is processed by the AI provider (Google Gemini, with Anthropic Claude as a fallback).

**BYOK API keys** are entered in the MultiSub app and stored in the macOS Keychain (Mac App Store builds always use the Keychain). Keys are sent only directly from your Mac to the AI provider you selected — never to Netflix and never to MultiSub's servers. Before sending subtitles to any BYOK provider (or custom URL), the app asks for your explicit consent naming that recipient.

**Network connections:**

- **"Netflix bilingual subtitles" mode** connects only to Netflix to fetch official subtitle tracks.
- **Built-in Free Hosted AI (default, after consent)** connects to `https://multisub-api.ncchen99.workers.dev` (Cloudflare Workers calling Google Gemini / Anthropic Claude) with the random device code, movie ID, subtitle batches, and target language. The server sees your IP address and stores only a salted hash of it for the day's quota.
- **On-device MLX models** contact Hugging Face (`huggingface.co`) only when checking model sizes or downloading weights (no subtitle text). Once downloaded, inference runs 100% locally offline.
- **Optional BYOK cloud providers** (Anthropic, OpenAI, OpenRouter, Google Gemini, or a custom URL) receive subtitle batches directly from your Mac under their respective privacy policies. Custom URLs must use `https://`; plain `http://` is allowed only for this Mac (`localhost`, `127.0.0.1`, `[::1]`).
- **Update checks** (GitHub direct-download builds only) query the public GitHub Releases API. Mac App Store builds contain no self-updater.

**We don't** require accounts; collect personal identity data, crash reports, or tracking analytics; use ad SDKs; sell user data; or download/store Netflix video.

**Contact:** https://github.com/ncchen99/Multisub/issues
