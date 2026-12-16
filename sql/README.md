# 追加機能のSQL Serverテーブル

作成日：2026-10-06。SQL Server 2016以降またはAzure SQL Database向け。

`001-create-analytics-tables.sql`はテーブル・制約・インデックスを作成する。`002-analytics-select-examples.sql`はデータ取得と記事の前月比のSELECT例。SSMS等で対象DBを選び、001をファイル全体として実行する。CREATE TABLE権限が必要。001は作成専用で、同名オブジェクトがあればエラーで終了する。再実行による移行は行わない。

## 作成するテーブル

| 対象 | テーブル | 主な保存列／粒度 |
| --- | --- | --- |
| デバイス | MonthlyDeviceAccess | 年月＋DeviceCategory、ActiveUsers、Sessions、ScreenPageViews |
| ブラウザ | MonthlyBrowserAccess | 年月＋Browser、ActiveUsers、Sessions、ScreenPageViews |
| OS | MonthlyOSAccess | 年月＋OperatingSystem、ActiveUsers、Sessions、ScreenPageViews |
| 参照元 | MonthlyTrafficSources | 年月＋SessionSource＋SessionMedium、Sessions、ActiveUsers |
| 検索キーワード | SearchQueryMonthly | SiteId＋年月＋SearchType＋QueryId、Clicks、Impressions、AveragePosition |
| 記事PV | MonthlyPageViews | 年月＋PageId、PageViews |
| ページマスター | AnalyticsPages | PageId、PageURL、PageTitle、自動生成PageKeyHash |
| 検索プロパティ | SearchConsoleSites | SiteId、SiteURL、自動生成SiteKeyHash |
| キーワードマスター | SearchConsoleQueries | QueryId、QueryText、自動生成QueryKeyHash |
| 取込管理 | AnalyticsImportRuns | データソース、年月、取得期間、状態、品質情報、GA4プロパティID／Search ConsoleサイトID |

月次のGA4テーブルは既存ダッシュボードに合わせて単一プロパティを想定する。複数プロパティのデータを同時に保存する場合は、事前に各集計のキーへPropertyIdを追加する。

各集計のImportRunIdは必須。外部キーで存在する取込実行と同じ年月を要求し、検索キーワードでは同じSiteIdも要求する。データソース・ReportType・SearchType・フィルターが対象テーブルと一致することは取込側で検証する。

## GA4から取得する項目

各レポートを選択した月全体で個別に取得する。

| ReportType | Dimensions | Metrics |
| --- | --- | --- |
| devices | deviceCategory | activeUsers、必要ならsessions / screenPageViews |
| browsers | browser | activeUsers、必要ならsessions / screenPageViews |
| operating_systems | operatingSystem | activeUsers、必要ならsessions / screenPageViews |
| traffic_sources | sessionSource、sessionMedium | sessions、必要ならactiveUsers |
| page_views | pagePath（複数ホストならhostNameも） | screenPageViews |

page_viewsは全ページをページング取得し、TOP5には絞らない。pageTitleを同時に集計すると同じURLがタイトル別に分かれるため、表示タイトルはページマスターとして別途解決する。タイトルはNULLも許容するので、画面側は未設定時にURLを表示できる。

参照元はセッション起点の流入元を表示する設計。pageReferrerによる直前URLの集計は含まない。紹介元サイトだけを表示するならSessionMedium='referral'で抽出する。各分類の人数は全体人数として合算しない。[GA4 API定義](https://developers.google.com/analytics/devguides/reporting/data/v1/api-schema)

## Search Consoleから取得する項目

SiteURLにはSearch Consoleに登録されている識別子をそのまま保存する。例：`https://nasuton.net/`、`sc-domain:nasuton.net`。SiteIdは実際にINSERTされたIDを使う。

月初〜月末を指定し、dimensions=[query]、aggregationType=byProperty、type=web/image/video/news、dataState=finalで取得する。SearchTypeにはリクエストのtypeを保存する。ページ・国・デバイス・検索表示の絞り込みは行わず、常に同じ集計条件を使う。DiscoverとGoogle Newsはこのキーワード表の対象外。

clicks / impressionsはAPIではdoubleで返る。取込側で非負整数であることとbigintの範囲を検証してから保存し、小数を暗黙に丸めない。positionは月全体のAPI値をAveragePositionに保存し、Impressions=0ならNULLにする。CTRはClicks/Impressionsで取得時に計算する。

検索日付は太平洋時間（America/Los_Angeles）。GA4の月次集計と同じ時間境界だとはみなさない。非公開クエリや返却上限があるため、ページングの完了は検索データ全体の完全性を保証しない。キーワード別値を足してサイト全体の総数としない。[Search Console API仕様](https://developers.google.com/webmaster-tools/v1/searchanalytics/query)

## PageIdとURLハッシュ

PageIdは`bigint IDENTITY(1,1)`の内部連番。URLのSHA-256はPageKeyHashという別のPERSISTED計算列で、SQL Serverが生成する。PageKeyHashをINSERT文に含めない。

今回の実行用SQLでは`HASHBYTES('SHA2_256', nvarchar列)`を使用する。入力はSQL ServerのUnicode文字列のバイト列（UTF-16LE）で、先の設計資料で例示したUTF-8とは異なる。C#等から検索する場合も同じSQL式を使うと、文字コードの取り違えを防げる。[HASHBYTES仕様](https://learn.microsoft.com/en-us/sql/t-sql/functions/hashbytes-transact-sql?view=sql-server-ver17)

```sql
DECLARE @PageURL nvarchar(2048) = N'https://nasuton.net/blog/example/';
SELECT PageId, PageURL
FROM dbo.AnalyticsPages
WHERE PageKeyHash = CONVERT(binary(32), HASHBYTES('SHA2_256', @PageURL));
```

検索で見つかったURLは元のURLとバイト単位で一致することを照合する。不一致はハッシュ衝突として処理を中止し、別の記事に統合しない。未登録ならPageURL、PageTitleだけをINSERTし、`OUTPUT INSERTED.PageId`で連番を受け取る。同時登録で一意制約に抵触した場合は既存行を再取得する。

URLの正規化は登録側で一貫させる。パスの大文字小文字・末尾スラッシュ・クエリを無条件に変換しない。URL変更後も同じ記事として比較する場合は、同じPageIdへの対応付けが必要。PageKeyHashと同様にSiteKeyHash、QueryKeyHashもSQL Serverが自動生成する。

文字列長は設計上の上限であり、APIの保証値ではない。SQLパラメータへ設定する前に長さを検証し、切り捨てない。分類列ではGA4の不明値も保持する。先頭・末尾の不要な空白がキーに混ざらないよう、登録時の処理を統一する。

計算列にインデックスを付けているため、登録接続にも001冒頭のSETオプションを適用する。特にARITHABORT ON、NUMERIC_ROUNDABORT OFFを確認する。[計算列インデックスの要件](https://learn.microsoft.com/en-us/sql/relational-databases/indexes/indexes-on-computed-columns?view=sql-server-ver17)

## 取込管理と前月比

1. 取込開始時にAnalyticsImportRunsをINSERTする。DataSourceはGA4またはSearchConsole。GA4はPropertyIdを指定しSiteIdをNULL、Search ConsoleはSiteIdを指定しPropertyIdをNULLにする。ReportType、MonthYear、実取得期間、ReportingTimeZoneも指定し、採番されたImportRunIdを使う。
2. 全ページを取得してステージングし、型・長さ・重複・件数・品質情報を検証する。NULL許容の指標は未取得をNULLとし、0を補わない。
3. 対象月の処理を直列化する。対象月・検索種別の集計置換と取込実行の成功更新を同一トランザクションで確定する。既存件数への加算や登録済みだからというスキップはしない。
4. 成功時はStatus='succeeded'、CompletedAtUtc、FetchedRowCount、IsPaginationComplete=1を設定する。ExpectedRowCountがあるなら取得行数と一致させる。IsFullMonthは対象タイムゾーンで月が終了済みで、実際の集計期間が月全体の場合だけ1にする。当月途中に月末までを指定したリクエストでは0にする。
5. HasQualityLimitationsは保守的に初期値1。GA4のother集約・しきい値・サンプリング等を確認して、問題がない場合だけ0にする。成功はデータ確定を意味しない。Search Consoleの非公開クエリ等による制約は維持する。
6. 失敗時は対象月の旧成功データを保持し、取込実行をStatus='failed'、CompletedAtUtcありで記録する。0行で正常終了した月も実行記録を保存する。

002の前月比は、同じPageIdの厳密な前月に結合する。両月とも同じGA4プロパティ・タイムゾーン・月全体・正常取得・品質制約なしの場合だけ比較する。前月未取得・前月行なしはNULL、前月PV=0は増減件数を出し比率のみNULL。画面はNULLを「—」として扱う。

初期の前月比較には少なくとも2か月分を全ページで取り込む。現在のMonthlyTopPagesだけでは前月に圏外だった記事のPVを復元できない。新テーブルにデータを保存した後、APIと画面を接続する必要がある。

## 検証結果

001と002はMicrosoft ScriptDomのSQL Server 2016用パーサー（TSql130Parser）で構文確認済み。SQL Serverへの接続・テーブル作成・実データ登録は実施していないため、実DBでの制約評価や実行確認は未実施。

Visual StudioのSQLツールがあるWindows環境では、次のコマンドで構文・テーブル数・外部キー参照先の存在を再確認できる。

```powershell
& 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -NoProfile -File sql\verify-sql.ps1
```
