/* SELECT例。001-create-analytics-tables.sql作成後に実行。
   @MonthYear、@SiteIdは対象に合わせて変更してください。
   APIでは文字列連結せずSQLパラメータとして渡してください。 */
SET NOCOUNT ON;
DECLARE @MonthYear char(7) = '2026-07';
DECLARE @SiteId bigint = 1;
DECLARE @MonthStart date = TRY_CONVERT(date, @MonthYear + '-01', 23);
IF @MonthStart IS NULL OR @MonthStart < CONVERT(date, '0001-02-01', 23)
    THROW 50003, N'対象年月が無効、または前月を計算できません。', 1;
DECLARE @PreviousMonth char(7) = CONVERT(char(7), DATEADD(month, -1, @MonthStart), 126);

-- 1：各分類の人数は、それぞれの粒度で取得した値を使う。
SELECT DeviceCategory, ActiveUsers, Sessions, ScreenPageViews
FROM dbo.MonthlyDeviceAccess WHERE MonthYear = @MonthYear
ORDER BY ActiveUsers DESC, DeviceCategory;

SELECT Browser, ActiveUsers, Sessions, ScreenPageViews
FROM dbo.MonthlyBrowserAccess WHERE MonthYear = @MonthYear
ORDER BY ActiveUsers DESC, Browser;

SELECT OperatingSystem, ActiveUsers, Sessions, ScreenPageViews
FROM dbo.MonthlyOSAccess WHERE MonthYear = @MonthYear
ORDER BY ActiveUsers DESC, OperatingSystem;

-- 2：全流入元。外部サイトの紹介に絞る場合はSessionMedium = N'referral'を追加。
SELECT SessionSource, SessionMedium, Sessions, ActiveUsers
FROM dbo.MonthlyTrafficSources WHERE MonthYear = @MonthYear
ORDER BY Sessions DESC, SessionSource, SessionMedium;

-- 2：検索キーワード。CTRは0～1。画面で100倍して%表示する。
SELECT
    m.SiteId,
    s.SiteURL,
    q.QueryText,
    m.Clicks,
    m.Impressions,
    CAST(
        CAST(m.Clicks AS decimal(28,9)) /
        NULLIF(CAST(m.Impressions AS decimal(28,9)), 0)
        AS decimal(12,9)
    ) AS CTR,
    m.AveragePosition
FROM dbo.SearchQueryMonthly AS m
INNER JOIN dbo.SearchConsoleQueries AS q
    ON q.QueryId = m.QueryId
INNER JOIN dbo.SearchConsoleSites AS s
    ON s.SiteId = m.SiteId
WHERE s.SiteURL = N'https://nasuton.net/blog/'
  AND m.MonthYear = @MonthYear
  AND m.SearchType = 'web'
ORDER BY m.Clicks DESC, m.Impressions DESC, m.QueryId;

-- 3：人気ページTOP5＋前月比。前月が未取得・制約ありなら比較値はNULL。
-- 前月行がない記事は0に補完しない。前月PV=0は比率のみNULL。
-- 同じGA4プロパティ・タイムゾーン・完全月の正常取得同士だけ比較する。
;WITH ComparablePages AS (
    SELECT c.MonthYear, c.PageId, p.PageTitle, p.PageURL, c.PageViews,
        CASE WHEN
            cr.DataSource = 'GA4' AND pr.DataSource = 'GA4'
            AND cr.ReportType = 'page_views' AND pr.ReportType = 'page_views'
            AND cr.PropertyId = pr.PropertyId
            AND cr.ReportingTimeZone = pr.ReportingTimeZone
            AND cr.Status = 'succeeded' AND pr.Status = 'succeeded'
            AND cr.IsFullMonth = 1 AND pr.IsFullMonth = 1
            AND cr.IsPaginationComplete = 1 AND pr.IsPaginationComplete = 1
            AND cr.HasQualityLimitations = 0 AND pr.HasQualityLimitations = 0
        THEN prev.PageViews END AS PreviousMonthPageViews
    FROM dbo.MonthlyPageViews AS c
    INNER JOIN dbo.AnalyticsPages AS p ON p.PageId = c.PageId
    INNER JOIN dbo.AnalyticsImportRuns AS cr ON cr.ImportRunId = c.ImportRunId
    LEFT JOIN dbo.MonthlyPageViews AS prev
        ON prev.PageId = c.PageId AND prev.MonthYear = @PreviousMonth
    LEFT JOIN dbo.AnalyticsImportRuns AS pr ON pr.ImportRunId = prev.ImportRunId
    WHERE c.MonthYear = @MonthYear
)
SELECT TOP (5)
    ROW_NUMBER() OVER (ORDER BY PageViews DESC, PageId) AS [Rank],
    MonthYear, PageId, PageTitle, PageURL, PageViews, PreviousMonthPageViews,
    PageViews - PreviousMonthPageViews AS ChangePageViews,
    CAST((CAST(PageViews AS decimal(28,6)) - CAST(PreviousMonthPageViews AS decimal(28,6)))
        / NULLIF(CAST(PreviousMonthPageViews AS decimal(28,6)), 0) * 100
        AS decimal(28,6)) AS ChangePercent,
    CASE
        WHEN PreviousMonthPageViews IS NULL THEN N'—'
        WHEN PageViews > PreviousMonthPageViews THEN N'↑'
        WHEN PageViews < PreviousMonthPageViews THEN N'↓'
        ELSE N'→'
    END AS ChangeArrow
FROM ComparablePages
ORDER BY PageViews DESC, PageId;
