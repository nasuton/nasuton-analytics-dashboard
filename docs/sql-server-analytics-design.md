# アクセス解析の追加項目：SQL Server列設計の検証

検証日：2026-09-29。設計案であり、DDL適用・DB変更・GA4への認証付きリクエストは実行していない。

## 確認範囲

- フロントエンド：README.md、js/config.js、js/model.js、index.html。
- 登録バッチ：D:/work/csharpe/GoolgeRepo/GoogleAnalytics.cs、Program.cs。
- 公開API：[store.go](https://github.com/nasuton/googleanalytics_API/blob/main/store.go)、README.md。
- GA4 Data API・SQL Server・Search Consoleの公式仕様。

実DBのDDL、SQL Serverバージョン、照合順序、実行中バッチのバージョンは未確認。以下の型・長さは推奨値であり、既存DBの実際の型ではない。対象GA4プロパティでのディメンション／指標の組合せは、実装時にcheckCompatibilityと少量のrunReportで最終確認する。

## 現行コードから分かったこと

1. GoogleAnalytics.cs:109-136はpageTitleとpagePathで集計し、上位5行のみ取得する。Program.cs:141-157は年月＋順位で既存判定する。このデータだけでは上位圏外だった記事の前月PVは分からない。
2. タイトル変更で同じURLが複数行に分かれる可能性がある。記事の照合にタイトルや順位を使用しない。
3. 登録済みの行は更新せずスキップするため、再取得による訂正が反映されない。
4. GoogleAnalytics.cs:38の取得指標はscreenPageViewsだが、Program.csではDailySessions.SessionCountに保存する。フロントはこれをセッションとして表示する。
5. GoogleAnalytics.cs:92の流入元指標はsessionsだが、フロントはAccessCountをアクティブユーザー数として扱う。

4と5は確認したローカルコード上の不整合。本番も同じ取得処理なら、既存データの再取得または列・画面名称の訂正が必要。列名だけを変えて異なる指標を混在させない。

## 共通方針

当面は現行と同じ単一GA4プロパティ・月単位の集計を想定する。

| 列 | 推奨SQL型 | 用途 |
| --- | --- | --- |
| MonthYear | char(7) NOT NULL | YYYY-MM。現行APIとの互換性を優先。アプリとCHECKで有効な年月を検証 |
| ImportRunId | bigint NOT NULL | その月の集計を生成した取込実行への外部キー |

新規設計だけなら月初をdateで保存する選択肢もあるが、今回は既存のMonthYear形式を継続する。複数プロパティを扱うならPropertyId bigintを各集計テーブルと一意キーに追加する。

件数にはbigint、秒数にはdecimal(18,3)、率を保存する場合はdecimal(12,9)を提案する。件数・秒数は非負、率は0〜1。日本語を含む文字列はnvarcharとする。以下の文字列長はGA4が保証する上限ではない。実データで長さを確認し、超過時は切り捨てず取込を停止して設計を見直す。

## 1. 記事ごとの前月比

### ページマスター：AnalyticsPages

| 列 | 推奨SQL型 | 用途 |
| --- | --- | --- |
| PageId | bigint IDENTITY NOT NULL | 主キー。月をまたいで変えない内部ID |
| PageURL | nvarchar(2048) NOT NULL | 対象記事の正規化済みURL |
| PageKeyHash | binary(32) NOT NULL | URLキーのSHA-256。一意制約を付ける |
| PageTitle | nvarchar(1024) NULL | 表示用タイトル。集計キーにしない |

URLは許可したホスト＋pagePathを基本にする。単一ホスト運用なら現在の固定ホストを継続できる。複数ホストが含まれるプロパティならhostNameも取得し、別ホストの同一パスを混ぜない。

pagePathはクエリを含まないため、クエリで記事を識別するサイトでは使用方針を変更する。パスの小文字化、末尾スラッシュ除去、URLデコードを無条件には行わない。URL変更を同じ記事として追跡するには、別途リダイレクト／記事IDの対応表が必要。

ハッシュの入力文字コードを一貫させる。2026-10-06に作成した実行用SQL（sql/001-create-analytics-tables.sql）では、SQL Serverのnvarchar列からSHA-256を生成するPERSISTED計算列を採用するため、入力はUTF-16LEとなる。同じハッシュが既存なら元URLも照合し、不一致はエラーとする。同時登録も一意制約で防ぎ、同じURLは同じPageIdを再利用する。実際の列定義・登録手順はsql/README.mdを参照。

長いURLを直接主キーにしない理由はSQL Serverのインデックスキー長制限。主キーは最大900バイトで、nvarchar(2048)の最大長はこれを超える。[Microsoft公式仕様](https://learn.microsoft.com/en-us/sql/sql-server/maximum-capacity-specifications-for-sql-server?view=sql-server-ver17)

### 月別PV：MonthlyPageViews

| 列 | 推奨SQL型 | 用途 |
| --- | --- | --- |
| MonthYear | char(7) NOT NULL | 対象年月 |
| PageId | bigint NOT NULL | AnalyticsPagesへの外部キー |
| PageViews | bigint NOT NULL | screenPageViews |
| ImportRunId | bigint NOT NULL | 取込実行への外部キー |

一意キー／主キー：(MonthYear, PageId)。記事単位のPVを全ページ保存し、画面に返す時だけTOP5に絞る。pageTitleをPV取得のディメンションから外し、表示タイトルを別途解決する。既存のMonthlyTopPagesは移行中に残せるが、新しい比較はMonthlyPageViewsを参照する。

保存しなくてよい列：Rank、PreviousMonthPageViews、ChangeRate、増減矢印。順位と比較値は取得時に算出する。

- 前月の結合条件はPageId＋厳密な前月。欠損月を飛ばす単純なLAGは使わない。
- 前月比(%) = (当月PV − 前月PV) × 100.0 / 前月PV。
- 前月PVが0なら比率はNULL。増減件数は表示できる。
- 前月の行がない場合、既定はNULL。全件取得済み・品質上の制約なし・同じ集計条件であることを確認した場合に限り0として扱える。
- 当月途中と前月全体を通常の前月比として並べない。当月を非表示にするか、暫定値と明記する。同日数比較には日別PVが別途必要。

Limit=5を外すだけでは不十分。runReportには返却件数の上限があるため、RowCountと実取得行数を照合し、安定した並び順でoffsetを進めて取得する。[runReport公式仕様](https://developers.google.com/analytics/devguides/reporting/data/v1/rest/v1beta/properties/runReport)

## 2. 参照元サイト：MonthlyTrafficSources

| 列 | 推奨SQL型 | GA4取得元／用途 |
| --- | --- | --- |
| MonthYear | char(7) NOT NULL | 対象年月 |
| SessionSource | nvarchar(255) NOT NULL | sessionSource |
| SessionMedium | nvarchar(128) NOT NULL | sessionMedium |
| Sessions | bigint NOT NULL | sessions：最低限必要な表示指標 |
| ActiveUsers | bigint NULL | activeUsers：人数も表示するなら取得 |
| EngagedSessions | bigint NULL | engagedSessions：流入の質も表示するなら取得 |
| ImportRunId | bigint NOT NULL | 取込実行への外部キー |

一意キー：(MonthYear, SessionSource, SessionMedium)。最大キー長は7＋510＋256＝773バイトで、900バイト以内。大文字小文字などの異なるGA4値を意図せず統合しないよう、キー列の照合順序・比較規則を決める。

最低限はSessionsを表示する。任意指標を採用する場合は全行で取得し、検証後にNOT NULLにする。未取得を0に置き換えない。

sessionSourceは「セッションの参照元」で、必ずしもドメイン名ではない。UTMによる名前や(direct)、(not set)も保持する。mediumと組にすることで同じ参照元のorganic、referral、cpcなどを区別する。外部サイトからの紹介に絞る画面は必要に応じてreferralを抽出する。

pageReferrerは直前ページのURLで、自サイト内のページも含むため、この表の代用にはしない。紹介された記事のURLまで必要なら別レポートとして設計する。[GA4のディメンション定義](https://developers.google.com/analytics/devguides/reporting/data/v1/api-schema)

## 3. デバイス別：MonthlyDeviceAccess

| 列 | 推奨SQL型 | GA4取得元／用途 |
| --- | --- | --- |
| MonthYear | char(7) NOT NULL | 対象年月 |
| DeviceCategory | nvarchar(32) NOT NULL | deviceCategory |
| ActiveUsers | bigint NOT NULL | activeUsers：現在の人数表示に合わせる |
| Sessions | bigint NULL | sessions：訪問回数も表示する場合 |
| ScreenPageViews | bigint NULL | screenPageViews：PVも表示する場合 |
| EngagedSessions | bigint NULL | engagedSessions：Sessionsとセットで取得 |
| ImportRunId | bigint NOT NULL | 取込実行への外部キー |

一意キー：(MonthYear, DeviceCategory)。分類はdesktop/mobile/tabletを中心に、不明値も保持する。割合・順位は保存不要。デバイスをまたぐ人数の合計をサイト全体の人数とみなさない。

ブラウザ／OSを追加するなら、同じ共通列と指標を持つMonthlyBrowserAccess(Browser nvarchar(128))、MonthlyOSAccess(OperatingSystem nvarchar(128))を別途取得する。各一意キーは年月＋分類名。デバイス×ブラウザ×OSの細かい集計から人数を足し上げても、各分類の重複排除済み人数にはならないため、表示する粒度で取得する。[GA4定義](https://developers.google.com/analytics/devguides/reporting/data/v1/api-schema)

## 4. 取得状況：AnalyticsImportRuns

0件、未取得、途中失敗を区別するための推奨管理テーブル。

| 列 | 推奨SQL型 | 用途 |
| --- | --- | --- |
| ImportRunId | bigint IDENTITY NOT NULL | 主キー |
| ReportType | varchar(40) NOT NULL | page_views / traffic_sources / devices等 |
| PropertyId | bigint NOT NULL | 取得対象GA4プロパティ |
| MonthYear | char(7) NOT NULL | 対象年月 |
| RequestedStartDate / RequestedEndDate | date NOT NULL | 実際の指定期間 |
| ReportingTimeZone | nvarchar(64) NOT NULL | GA4応答のタイムゾーン |
| RetrievedAtUtc | datetime2(3) NOT NULL | 取得日時。UTC |
| Status | varchar(16) NOT NULL | running / succeeded / failed |
| ExpectedRowCount / FetchedRowCount | bigint NULL | APIの行数と実取得行数 |
| IsFullMonth | bit NOT NULL | 月全体を対象とした取得か。データ確定保証とは別 |
| IsPaginationComplete | bit NOT NULL | 全ページ取得の完了 |
| HasQualityLimitations | bit NOT NULL | other集約・しきい値・サンプリング等 |
| MetadataJson | nvarchar(max) NULL | 品質・タイムゾーン等の応答メタデータ |

全行をステージングして検証後、対象月のデータ置換と成功状態を同一トランザクションで確定する。失敗した場合は以前の成功データを維持する。0行で成功した月も管理テーブルに残す。succeededは取込成功の意味で、GA4側の確定や欠損なしを意味しない。

月別に再取得できるようにし、既存行があるだけでスキップしない。再取得時に件数を加算しない。対象月単位で処理を直列化し、同時実行で異なる取得結果が混ざることを防ぐ。

応答のタイムゾーンと画面のAsia/Tokyoを照合する。異なるタイムゾーンで既に集計された月次値は、取得日時を変換しても日本時間の月次集計にはならない。[ResponseMetaData公式仕様](https://developers.google.com/analytics/devguides/reporting/data/v1/rest/v1beta/ResponseMetaData)

## 5. 後続候補に必要な追加列

| 機能 | 保存先・追加列案 | 補足 |
| --- | --- | --- |
| 平均エンゲージメント時間 | MonthlyOverviewにUserEngagementDurationSeconds decimal(18,3)、Sessions bigint、必要ならEngagedSessions bigint | userEngagementDurationを保存。アクティブユーザー当たりは既存ActiveUsersで割り、セッション当たりはSessionsで割る。どちらの平均か画面に明記。分母0はNULL |
| 直帰率 | 列追加不要 | 1 − 既存EngagementRate。百分率化は表示時のみ |
| 新規／リピーター | MonthlyVisitorTypesにMonthYear、VisitorType nvarchar(32)、TotalUsers bigint、Sessions bigint、ImportRunId | newVsReturning × totalUsers/sessionsで取得。キーは年月＋分類。新規・リピーターの人数は期間内に重複しうる。Sessionsの構成比は「訪問の構成比」と表示する。ActiveUsers−NewUsersでは算出しない |
| 時間帯×曜日 | MonthlyWeekdayHoursにMonthYear、DayOfWeek tinyint、Hour tinyint、Sessions bigint、ImportRunId | dayOfWeek(0=日曜〜6=土曜) × hour(0〜23)。キーは年月＋曜日＋時。曜日ごとの出現回数で割った平均を出すなら、取得期間から分母を求める。取込済みの欠損セルのみ0補完を検討 |
| Google検索キーワード | SearchQueryMonthlyにSiteId bigint、MonthYear char(7)、SearchType varchar(16)、QueryId bigint、Clicks bigint、Impressions bigint、AveragePosition decimal(18,6)、取込管理ID | Search Consoleから月全体を取得。キーはサイト＋年月＋検索種別＋クエリID。別マスターにQueryText nvarchar(2048)等を保持し、長い文字列を主キーにしない。CTRはClicks/Impressions。ページ別も必要ならPageIdを集計粒度とキーに追加 |

newVsReturningはディメンション名である。標準Data APIスキーマにはreturningUsersという指標名は掲載されていないため、その名前を決め打ちでリクエストしない。既存MonthlyOverviewへの追加指標は月全体を同一条件で取得し、人数を日別から足し上げない。[GA4定義](https://developers.google.com/analytics/devguides/reporting/data/v1/api-schema)

Search Consoleは別データソース・別取込管理にする。クエリの非公開・返却制限があり、クエリ別合計を検索全体の総数とみなさない。平均掲載順位は月全体のAPI値を保存し、単純な日平均をしない。CTRの分母0はNULL。日付境界はGA4と同一と仮定しない。[Search Analytics query仕様](https://developers.google.com/webmaster-tools/v1/searchanalytics/query)

## 実装前に残る検証

1. 実DBの列型、最大長、NULL、PK/UNIQUE、照合順序、既存重複を確認する。
2. 稼働中のC#バッチが確認したローカルコードと同じかを確認し、PV／セッション／人数の不整合を解消する。
3. 対象プロパティで各レポートの[checkCompatibility](https://developers.google.com/analytics/devguides/reporting/data/v1/rest/v1beta/properties/checkCompatibility)と試験取得を行う。
4. 直近の完了月でページ全件、参照元、デバイスの値・長さ・品質情報を検証する。人数の分類合計は全体人数との一致条件にしない。
5. 同じ月を2回取り込んでも増殖しないこと、途中失敗で旧データが残ること、前月欠損・0・圏外の記事を正しく区別できることを確認する。

最初の追加範囲はMonthlyPageViews、MonthlyTrafficSources、MonthlyDeviceAccessと、そのページマスター・取込管理。既存APIのJSON名は維持しつつ新しい保存先へ対応させる。現状のまま新テーブルを作るだけでは、APIも画面も追加データを読み出さない。
