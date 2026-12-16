# GA4／Search Console → SQL Server登録バッチ

2026-10-06改修。対象はD:/work/csharpe/GoolgeRepo_Test/Program.csとSqlDataAccess.cs。

## 登録先

| 取得元 | 登録テーブル |
| --- | --- |
| GA4 deviceCategory | MonthlyDeviceAccess |
| GA4 browser | MonthlyBrowserAccess |
| GA4 operatingSystem | MonthlyOSAccess |
| GA4 sessionSource / sessionMedium | MonthlyTrafficSources |
| GA4 pagePath / screenPageViews | MonthlyPageViews、AnalyticsPages |
| Search Console query | SearchQueryMonthly、SearchConsoleQueries、SearchConsoleSites |
| バッチ実行状態 | AnalyticsImportRuns |

事前にsql/001-create-analytics-tables.sqlの10テーブルを作成する。バッチ自身はテーブルを作成しない。

## 実行設定

既存Program.csのGoogle認証JSONパス・GA4プロパティID・SQL接続設定・開始日／終了日を引き継ぐ。今回確認した期間は2024-04-16〜2026-08-31。SQLパスワード等をこの説明ファイルには記載しない。

必要に応じて次の環境変数で上書きできる。

| 環境変数 | 用途／既定値 |
| --- | --- |
| IMPORT_START_DATE / IMPORT_END_DATE | YYYY-MM-DD。未指定なら既存の日付 |
| GA4_CREDENTIALS | 認証JSONのパス。未指定なら既存設定 |
| GA4_PROPERTY_ID | 数値ID。未指定なら既存設定 |
| SQL_SERVER / SQL_DATABASE / SQL_USER / SQL_PASSWORD | 未指定なら既存設定 |
| SITE_ORIGIN | 記事URLのスキーム＋ホスト。既定https://nasuton.net |
| SEARCH_CONSOLE_SITE | Search Consoleに登録されている識別子。既定https://nasuton.net/。ドメインプロパティならsc-domain:nasuton.net等を指定 |
| SEARCH_CONSOLE_TYPES | web,image,video,newsのカンマ区切り。既定web |

同じサービスアカウントにGA4とSearch Consoleの対象プロパティへのアクセス権が必要。Search Consoleの権限・プロパティ名・取得可能な履歴が合わない場合は、その検索集計を失敗として記録し、他のGA4集計は続行する。古い期間の検索キーワードはAPIに履歴が残っていない場合がある。開始日を変更しても失われた履歴を復元することはできない。

## 保存処理

- レポートごとに全ページをメモリーへ取得し、列順序・数値・文字列長・重複・GA4の行数を検証してからSQL更新を開始する。
- 月別データは対象月のDELETE＋INSERTで置換する。旧データ削除・新データ登録・実行状態の成功更新を同一トランザクションで確定する。SQLエラー時は全体をRollbackし、旧集計を維持する。
- 取込実行は先にrunningとして記録し、成功／失敗を別途記録する。未取得や失敗を0件に置き換えない。正常な0件取得はその月を空に置換して成功記録を残す。
- 同時実行はSQL Serverのsp_getapplockで直列化する。現在のDDLは単一GA4プロパティ用なので、別プロパティの成功履歴があるDBへの書込みは拒否する。
- PageIdはSQL採番。URLハッシュで既存マスターを探して元文字列も照合し、同じ記事のIDを再利用する。検索プロパティ・キーワードも同じ方式。
- 表示タイトルはpagePath＋pageTitleの別レポートから最多PVのタイトルを選ぶ。タイトル取得に失敗してもPV集計は保存し、既存タイトルを維持する。PVはpagePathのみのレポートを使用する。
- 初月途中・最終月途中・当月はIsFullMonth=0。GA4の品質制約とタイムゾーンを記録し、前月比較SQLが不完全な比較を避けられるようにする。
- Search Consoleの非公開クエリ・返却制限は品質制約として記録する。CTRはSQLから算出するため保存しない。
- SqlDataAccess.Disposeは未完了トランザクションをRollbackする。Commitは明示呼出しのみ。ExecuteScalarにも共通のタイムアウトを適用し、存在チェックもパラメーター化する。

SQL接続の証明書設定は既存のEncrypt=true／TrustServerCertificate=trueを引き継いでいる。

一部でも取得・保存に失敗した場合、バッチの終了コードは1。すべて成功した場合は0。失敗したレポートの旧データを画面で最新と誤認しないよう、API側で取込履歴の状態も参照するとよい。

## 検証

既存プロジェクトと同じ.NET 10・Google.Analytics.Data.V1Beta 2.0.0-beta11・Microsoft.Data.SqlClient 7.1.0でビルドを確認。API／DBに接続しない検証用プログラムで、ページング、期間境界、タイムゾーン、数値範囲、重複、列長、タイトル選定、Search Console応答・権限エラー等を確認した。

Googleへの認証付き実取得・SQL Serverへの実登録は実施していない。
