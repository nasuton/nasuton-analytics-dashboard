# GA4／Search Consoleの取得パラメーターとSQL登録列

確認日：2026-10-06。D:/work/csharpe/GoolgeRepo_Test/Program.csおよびSqlDataAccess.csのRunReportRequest、SqlParameter、ExecuteNonQueryの形式に合わせた例。添付ファイルは変更していない。APIの認証付き実行・SQL登録は未実施。

## 1. GA4の5レポート

単一月の月初〜月末を指定する。次の順序でDimensions／Metricsを設定した場合の割当である。

| 保存先 | ReportType | Dimensions（順序通り） | Metrics（順序通り） |
| --- | --- | --- | --- |
| MonthlyDeviceAccess | devices | deviceCategory | activeUsers, sessions, screenPageViews |
| MonthlyBrowserAccess | browsers | browser | activeUsers, sessions, screenPageViews |
| MonthlyOSAccess | operating_systems | operatingSystem | activeUsers, sessions, screenPageViews |
| MonthlyTrafficSources | traffic_sources | sessionSource, sessionMedium | sessions, activeUsers |
| MonthlyPageViews | page_views | pagePath | screenPageViews |

DimensionsにyearMonthは不要。1回のリクエストが1か月だけなので、MonthYearは指定したmonthStartからyyyy-MMで作る。複数月をまとめて取得する場合はyearMonthを追加し、列の位置とユーザー数の集計方法を見直す。

デバイス・ブラウザ・OSは別々に取得する。3つを同じDimensionsに指定すると交差集計になり、各分類の人数を足し上げても重複排除済み人数にはならない。

参照元はsessionSourceとsessionMediumの組を使う。pageReferrerはサイト内の直前ページも含む別概念。sessionSourceはドメイン以外にUTMの値も含むため、そのまま保存する。[GA4 API定義](https://developers.google.com/analytics/devguides/reporting/data/v1/api-schema)

## 2. 共通のC#リクエスト生成例

Program.csに追加する場合は、using System.Globalization、using System.Dataも使用する。以下は取得方法のサンプルで、SQLへの更新処理は含めない。

```csharp
static RunReportRequest CreateMonthlyRequest(
    string propertyId,
    DateTime monthStart,
    string[] dimensionNames,
    string[] metricNames,
    long offset = 0)
{
    if (monthStart.Day != 1)
        throw new ArgumentException("月初を指定してください。", nameof(monthStart));

    var monthEnd = monthStart.AddMonths(1).AddDays(-1);
    var request = new RunReportRequest
    {
        Property = $"properties/{propertyId}",
        DateRanges =
        {
            new DateRange
            {
                StartDate = monthStart.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture),
                EndDate = monthEnd.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)
            }
        },
        Limit = 10_000,
        Offset = offset
    };
    foreach (var name in dimensionNames)
    {
        request.Dimensions.Add(new Dimension { Name = name });
        // ページング中に並び順がぶれないよう、すべての分類を順にソートする。
        request.OrderBys.Add(new OrderBy
        {
            Dimension = new OrderBy.Types.DimensionOrderBy { DimensionName = name },
            Desc = false
        });
    }
    foreach (var name in metricNames)
        request.Metrics.Add(new Metric { Name = name });
    return request;
}
```

各レポートの呼び出し例：

```csharp
var monthStart = new DateTime(2026, 9, 1);
var commonMetrics = new[] { "activeUsers", "sessions", "screenPageViews" };

var deviceRequest = CreateMonthlyRequest(propertyId, monthStart,
    new[] { "deviceCategory" }, commonMetrics);
var browserRequest = CreateMonthlyRequest(propertyId, monthStart,
    new[] { "browser" }, commonMetrics);
var osRequest = CreateMonthlyRequest(propertyId, monthStart,
    new[] { "operatingSystem" }, commonMetrics);
var sourceRequest = CreateMonthlyRequest(propertyId, monthStart,
    new[] { "sessionSource", "sessionMedium" }, new[] { "sessions", "activeUsers" });
var pageRequest = CreateMonthlyRequest(propertyId, monthStart,
    new[] { "pagePath" }, new[] { "screenPageViews" });

RunReportResponse response = client.RunReport(deviceRequest);
```

上の呼び出しは各レポートの最初のページだけである。response.RowCountがresponse.Rows.Countより多い場合は、取得済み行数をOffsetに指定し同じ月・同じディメンション・指標で続きを取得する。RowCountと実取得行数が一致するまで取得する。途中で空ページが返る／行数が変わる／重複が出る場合は、その月を確定せずリトライする。全行を取得してもGA4のother集約・しきい値・サンプリングによる制約がないとは限らない。

Limit=5やTOP5相当のフィルターはpage_views取得時には使わない。現行の人気ページTOP5はSQLまたは画面側で選ぶ。[runReport仕様](https://developers.google.com/analytics/devguides/reporting/data/v1/rest/v1beta/properties/runReport)

## 3. rowからSQLへの割当

| 保存先 | DimensionValues | MetricValues |
| --- | --- | --- |
| MonthlyDeviceAccess | [0] → DeviceCategory | [0] → ActiveUsers, [1] → Sessions, [2] → ScreenPageViews |
| MonthlyBrowserAccess | [0] → Browser | [0] → ActiveUsers, [1] → Sessions, [2] → ScreenPageViews |
| MonthlyOSAccess | [0] → OperatingSystem | [0] → ActiveUsers, [1] → Sessions, [2] → ScreenPageViews |
| MonthlyTrafficSources | [0] → SessionSource, [1] → SessionMedium | [0] → Sessions, [1] → ActiveUsers |
| MonthlyPageViews | [0] → ページパス → PageURL → ページマスターのPageId | [0] → PageViews |

GA4の件数は文字列で返るので、SQLのbigintに対応するlongへ変換する。変換できない値・負数・桁超過・文字列長超過は取込失敗にする。

```csharp
static long ParseCount(string value)
{
    if (!long.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out var count))
        throw new InvalidOperationException($"不正な件数: {value}");
    return count;
}

// importRunIdはAnalyticsImportRunsへ先に登録して取得したID。
// この例は1行の登録部分のみ。取得・検証は全件完了してから行う。
var insertParameters = new List<SqlParameter>
{
    new SqlParameter("@MonthYear", SqlDbType.Char, 7)
        { Value = monthStart.ToString("yyyy-MM", CultureInfo.InvariantCulture) },
    new SqlParameter("@DeviceCategory", SqlDbType.NVarChar, 32)
        { Value = row.DimensionValues[0].Value },
    new SqlParameter("@ActiveUsers", SqlDbType.BigInt)
        { Value = ParseCount(row.MetricValues[0].Value) },
    new SqlParameter("@Sessions", SqlDbType.BigInt)
        { Value = ParseCount(row.MetricValues[1].Value) },
    new SqlParameter("@ScreenPageViews", SqlDbType.BigInt)
        { Value = ParseCount(row.MetricValues[2].Value) },
    new SqlParameter("@ImportRunId", SqlDbType.BigInt) { Value = importRunId }
};

sqlDataAccess.ExecuteNonQuery(@"
    INSERT INTO dbo.MonthlyDeviceAccess
        (MonthYear, DeviceCategory, ActiveUsers, Sessions, ScreenPageViews, ImportRunId)
    VALUES
        (@MonthYear, @DeviceCategory, @ActiveUsers, @Sessions, @ScreenPageViews, @ImportRunId);",
    insertParameters);
```

ブラウザ／OSも同じ3指標で登録できる。参照元は指標順序が異なる点に注意。件数文字列を直接SqlParameterのValueに入れる現在の形式より、SqlDbTypeとlongを明示する方が列の型と一致する。

## 4. ページマスターとタイトル

pagePathはクエリを含まないパス。現在の単一ホスト運用では、許可した固定ホスト（https://nasuton.net）とパスからPageURLを作る。複数ホストを集計する場合はDimensions=[hostName,pagePath]にし、[0]がホスト、[1]がパスになる。受け入れるホストを限定する。

同じPageURLのAnalyticsPagesを検索し、既存のPageIdを再利用する。なければPageURLをINSERTし、OUTPUT INSERTED.PageIdをExecuteScalar<long>で受け取る。PageIdもPageKeyHashもGA4の取得項目には指定しない。ハッシュはSQLが計算する。

PageTitleをGA4で取得するなら、別レポートとしてDimensions=[pagePath,pageTitle]、Metrics=[screenPageViews]を指定できる。ただし同じパスに複数タイトルが返りうる。たとえばその月に最もPVが多かったタイトルを表示用として選ぶなど、ルールを決める。このレポートの行をそのままMonthlyPageViewsに登録しない。WordPress等からタイトルを解決してもよい。タイトルなしでもPageURLを表示できる。

## 5. Search Consoleのパラメーター

SearchQueryMonthly、SearchConsoleQueriesのデータはGA4のRunReportRequestでは取得しない。Search Analytics APIを使用する。

```http
POST https://www.googleapis.com/webmasters/v3/sites/{URLエンコードしたsiteUrl}/searchAnalytics/query
Authorization: Bearer {アクセストークン}
Content-Type: application/json
```

```json
{
  "startDate": "2026-09-01",
  "endDate": "2026-09-30",
  "dimensions": ["query"],
  "type": "web",
  "aggregationType": "byProperty",
  "dataState": "final",
  "rowLimit": 25000,
  "startRow": 0
}
```

siteUrlはSearch Console登録値（例：https://nasuton.net/、sc-domain:nasuton.net）。サービスアカウントを使う場合は、そのアカウントに対象Search Consoleプロパティのアクセス権も付ける。GA4アクセス権だけでは取得できない。認可スコープはhttps://www.googleapis.com/auth/webmasters.readonlyを使用できる。

| 登録先 | 取得元 |
| --- | --- |
| SearchConsoleSites.SiteURL | リクエスト対象siteUrl |
| SearchConsoleQueries.QueryText | rows[i].keys[0] |
| SearchQueryMonthly.QueryId | QueryTextに対応するマスターの内部ID |
| SearchQueryMonthly.SiteId | 対象プロパティのマスターの内部ID |
| SearchQueryMonthly.MonthYear | 指定開始日のyyyy-MM |
| SearchQueryMonthly.SearchType | リクエストのtype（web/image/video/news） |
| SearchQueryMonthly.Clicks | rows[i].clicks |
| SearchQueryMonthly.Impressions | rows[i].impressions |
| SearchQueryMonthly.AveragePosition | rows[i].position（表示回数0ならNULL） |
| SearchQueryMonthly.ImportRunId | 自分で作成した取込実行のID |

クリック数・表示回数はJSONではdouble。非負整数でbigintの範囲内か検証し、丸めずに保存する。AveragePositionはdecimal(18,6)に合わせる。SQLパラメーターにはSqlDbType.Decimal、Precision=18、Scale=6を指定する。ctrは保存せずClicks/Impressionsで計算する。

startRowを実取得行数ずつ増やして返却ページを取得する。ページングしてもAPIがすべての検索クエリを返す保証はない。非公開クエリや上限を含むため、キーワードの合計を検索全体の合計とみなさない。日付は太平洋時間であり、GA4の月次境界と一致するとは限らない。[Search Analytics仕様](https://developers.google.com/webmaster-tools/v1/searchanalytics/query)

## 6. 取込管理へ保存する情報

AnalyticsImportRunsは自分のバッチが作る記録。GA4のレポートディメンションにImportRunIdを指定しない。

- DataSource：GA4またはSearchConsole。
- ReportType：上のレポート名。検索クエリはsearch_queries。
- PropertyId：GA4リクエストに使用する数値ID。Search Consoleの場合はNULL。
- SiteId：Search ConsoleのマスターID。GA4の場合はNULL。
- MonthYear、RequestedStartDate、RequestedEndDate：リクエスト対象期間。
- ReportingTimeZone：GA4はresponse.metadata.timeZone、Search ConsoleはAmerica/Los_Angeles。
- ExpectedRowCount：GA4はresponse.RowCount。Search Consoleは総行数を返さないのでNULL。
- FetchedRowCount：すべてのページで実際に取得した行数。
- HasQualityLimitations：GA4応答のother集約・しきい値・サンプリング等の情報を確認。Search Consoleは非公開クエリ等の制約を保持。
- IsFullMonth：対象タイムゾーンで終了済みの月全体を取得した場合だけ1。当月途中や部分月は0。
- StartedAtUtc／CompletedAtUtc、Status、IsPaginationComplete、MetadataJson：バッチが記録する。

取得したデータの全件検証後、対象月のデータ置換と実行状態の成功更新を同一トランザクションで確定する。再取得では件数を加算せず、既存データを更新／置換する。

## 7. 添付の登録処理で調整する点

Program.cs:67-75は開始日2024-04-16をそのまま最初のmonthStartにしている。2024-04の取得は部分月になる。初月を月初から取得したい場合はnew DateTime(startDate.Year,startDate.Month,1)から始める。計測開始が16日なら、その月を部分月として保持し、通常の前月比に使わない。

Program.csの「SELECT COUNT→登録済みならcontinue」は、月次再取得の訂正を反映しない。今回の表は年月＋分類（記事はPageId）が一意キーなので、全件取込時は対象月の置換または更新を行う。

SqlDataAccess.cs:36-46はDisposeでCommitする。GA4取得や数値変換の例外ではDBメソッドのRollback処理が実行されない場合があり、既に書いた行がDispose時にCommitされうる。本番の月次更新は全件取得・検証を先に行い、SQL更新には明示的なCommit／Rollbackを用意する。

SQL計算列のインデックスに必要なSETオプションはsql/001-create-analytics-tables.sql冒頭と同じものを登録接続にも適用する。

各GA4レポートの組合せは公式の標準項目を使用しているが、対象プロパティでの実行は未検証。実装時に[checkCompatibility](https://developers.google.com/analytics/devguides/reporting/data/v1/rest/v1beta/properties/checkCompatibility)と試験取得で確認する。
