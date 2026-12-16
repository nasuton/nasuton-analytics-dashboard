/*
  SQL Server 2016+ / Azure SQL Database
  対象DBを選択して、このファイル全体を実行してください。
  月次GA4集計は単一プロパティを想定。MonthYearは既存APIと同じYYYY-MM。
  同名オブジェクトがある場合は中止します。既存テーブルの移行は行いません。
  PageId / SiteId / QueryIdはSQL Serverの連番です。
  ハッシュ計算列にはINSERTしません。SQLのnvarcharバイト列から自動計算します。
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET QUOTED_IDENTIFIER ON;
SET NUMERIC_ROUNDABORT OFF;

IF @@TRANCOUNT <> 0
    THROW 50001, N'既存のトランザクションを終了してから実行してください。', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF EXISTS (
        SELECT 1 FROM sys.objects AS o
        INNER JOIN sys.schemas AS s ON s.schema_id = o.schema_id
        WHERE s.name = N'dbo' AND o.name IN (
            N'AnalyticsPages', N'SearchConsoleSites', N'SearchConsoleQueries',
            N'AnalyticsImportRuns', N'MonthlyDeviceAccess', N'MonthlyBrowserAccess',
            N'MonthlyOSAccess', N'MonthlyTrafficSources', N'MonthlyPageViews',
            N'SearchQueryMonthly'
        )
    )
        THROW 50002, N'作成対象と同名のオブジェクトがあります。既存定義を確認してください。', 1;

    -- 共通：ページマスター。タイトル・順位をページの識別に使わない。
    CREATE TABLE dbo.AnalyticsPages (
        PageId bigint IDENTITY(1,1) NOT NULL,
        PageURL nvarchar(2048) COLLATE Latin1_General_100_BIN2 NOT NULL,
        PageKeyHash AS CONVERT(binary(32), HASHBYTES('SHA2_256', PageURL)) PERSISTED,
        PageTitle nvarchar(1024) NULL,
        CreatedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_AnalyticsPages_CreatedAt DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_AnalyticsPages PRIMARY KEY CLUSTERED (PageId),
        CONSTRAINT UQ_AnalyticsPages_Hash UNIQUE NONCLUSTERED (PageKeyHash),
        CONSTRAINT CK_AnalyticsPages_URL CHECK (
            LEN(PageURL) > 0 AND
            (PageURL LIKE N'https://%' OR PageURL LIKE N'http://%')
        )
    );

    -- 2：Search Consoleプロパティ。URL-prefixとDomainの両方を保持できる。
    CREATE TABLE dbo.SearchConsoleSites (
        SiteId bigint IDENTITY(1,1) NOT NULL,
        SiteURL nvarchar(2048) COLLATE Latin1_General_100_BIN2 NOT NULL,
        SiteKeyHash AS CONVERT(binary(32), HASHBYTES('SHA2_256', SiteURL)) PERSISTED,
        CONSTRAINT PK_SearchConsoleSites PRIMARY KEY CLUSTERED (SiteId),
        CONSTRAINT UQ_SearchConsoleSites_Hash UNIQUE NONCLUSTERED (SiteKeyHash),
        CONSTRAINT CK_SearchConsoleSites_URL CHECK (
            LEN(SiteURL) > 0 AND
            (SiteURL LIKE N'https://%' OR SiteURL LIKE N'http://%'
             OR SiteURL LIKE N'sc-domain:%')
        )
    );

    -- 2：検索キーワードマスター。長い文字列を主キーにしない。
    CREATE TABLE dbo.SearchConsoleQueries (
        QueryId bigint IDENTITY(1,1) NOT NULL,
        QueryText nvarchar(2048) COLLATE Latin1_General_100_BIN2 NOT NULL,
        QueryKeyHash AS CONVERT(binary(32), HASHBYTES('SHA2_256', QueryText)) PERSISTED,
        CONSTRAINT PK_SearchConsoleQueries PRIMARY KEY CLUSTERED (QueryId),
        CONSTRAINT UQ_SearchConsoleQueries_Hash UNIQUE NONCLUSTERED (QueryKeyHash),
        CONSTRAINT CK_SearchConsoleQueries_Text CHECK (LEN(QueryText) > 0)
    );

    -- 共通：0件と未取得を区別し、前月比の比較条件を判定する。
    CREATE TABLE dbo.AnalyticsImportRuns (
        ImportRunId bigint IDENTITY(1,1) NOT NULL,
        DataSource varchar(16) COLLATE Latin1_General_100_BIN2 NOT NULL,
        ReportType varchar(40) COLLATE Latin1_General_100_BIN2 NOT NULL,
        PropertyId bigint NULL, -- GA4プロパティID。Search ConsoleではNULL。
        SiteId bigint NULL,     -- Search Consoleの場合のみ指定。
        MonthYear char(7) NOT NULL,
        RequestedStartDate date NOT NULL,
        RequestedEndDate date NOT NULL,
        ReportingTimeZone nvarchar(64) NOT NULL,
        StartedAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_AnalyticsImportRuns_StartedAt DEFAULT SYSUTCDATETIME(),
        CompletedAtUtc datetime2(3) NULL,
        Status varchar(16) COLLATE Latin1_General_100_BIN2 NOT NULL
            CONSTRAINT DF_AnalyticsImportRuns_Status DEFAULT 'running',
        ExpectedRowCount bigint NULL,
        FetchedRowCount bigint NULL,
        IsFullMonth bit NOT NULL
            CONSTRAINT DF_AnalyticsImportRuns_FullMonth DEFAULT 0,
        IsPaginationComplete bit NOT NULL
            CONSTRAINT DF_AnalyticsImportRuns_Pagination DEFAULT 0,
        HasQualityLimitations bit NOT NULL
            CONSTRAINT DF_AnalyticsImportRuns_Quality DEFAULT 1,
        MetadataJson nvarchar(max) NULL,
        CONSTRAINT PK_AnalyticsImportRuns PRIMARY KEY CLUSTERED (ImportRunId),
        CONSTRAINT UQ_AnalyticsImportRuns_Month UNIQUE (ImportRunId, MonthYear),
        CONSTRAINT UQ_AnalyticsImportRuns_Site UNIQUE (ImportRunId, MonthYear, SiteId),
        CONSTRAINT FK_AnalyticsImportRuns_Site FOREIGN KEY (SiteId)
            REFERENCES dbo.SearchConsoleSites (SiteId),
        CONSTRAINT CK_AnalyticsImportRuns_Source CHECK (
            (DataSource = 'GA4' AND PropertyId IS NOT NULL AND PropertyId > 0 AND SiteId IS NULL)
            OR (DataSource = 'SearchConsole' AND PropertyId IS NULL AND SiteId IS NOT NULL)
        ),
        CONSTRAINT CK_AnalyticsImportRuns_Month CHECK (
            MonthYear COLLATE Latin1_General_100_BIN2 LIKE '[0-9][0-9][0-9][0-9]-[0-9][0-9]'
            AND TRY_CONVERT(date, MonthYear + '-01', 23) IS NOT NULL
        ),
        CONSTRAINT CK_AnalyticsImportRuns_Dates CHECK (
            RequestedStartDate <= RequestedEndDate
            AND CONVERT(char(7), RequestedStartDate, 126) = MonthYear
            AND CONVERT(char(7), RequestedEndDate, 126) = MonthYear
            AND (IsFullMonth = 0 OR
                 (DAY(RequestedStartDate) = 1 AND RequestedEndDate = EOMONTH(RequestedStartDate)))
        ),
        CONSTRAINT CK_AnalyticsImportRuns_Status CHECK (
            (Status = 'running' AND CompletedAtUtc IS NULL)
            OR (Status IN ('succeeded', 'failed') AND CompletedAtUtc IS NOT NULL)
        ),
        CONSTRAINT CK_AnalyticsImportRuns_CompletedAt CHECK (
            CompletedAtUtc IS NULL OR CompletedAtUtc >= StartedAtUtc
        ),
        CONSTRAINT CK_AnalyticsImportRuns_Counts CHECK (
            (ExpectedRowCount IS NULL OR ExpectedRowCount >= 0)
            AND (FetchedRowCount IS NULL OR FetchedRowCount >= 0)
        ),
        CONSTRAINT CK_AnalyticsImportRuns_Success CHECK (
            Status <> 'succeeded' OR (
                IsPaginationComplete = 1 AND FetchedRowCount IS NOT NULL
                AND (ExpectedRowCount IS NULL OR ExpectedRowCount = FetchedRowCount)
            )
        ),
        CONSTRAINT CK_AnalyticsImportRuns_TimeZone CHECK (LEN(ReportingTimeZone) > 0),
        CONSTRAINT CK_AnalyticsImportRuns_Json CHECK (MetadataJson IS NULL OR ISJSON(MetadataJson) = 1)
    );
    CREATE INDEX IX_AnalyticsImportRuns_ReportMonth
        ON dbo.AnalyticsImportRuns (DataSource, ReportType, MonthYear, Status);

    -- 1：デバイス別。GA4 deviceCategory × activeUsers / sessions / screenPageViews。
    CREATE TABLE dbo.MonthlyDeviceAccess (
        MonthYear char(7) NOT NULL,
        DeviceCategory nvarchar(32) COLLATE Latin1_General_100_BIN2 NOT NULL,
        ActiveUsers bigint NOT NULL,
        Sessions bigint NULL,
        ScreenPageViews bigint NULL,
        ImportRunId bigint NOT NULL,
        CONSTRAINT PK_MonthlyDeviceAccess PRIMARY KEY CLUSTERED (MonthYear, DeviceCategory),
        CONSTRAINT FK_MonthlyDeviceAccess_Run FOREIGN KEY (ImportRunId, MonthYear)
            REFERENCES dbo.AnalyticsImportRuns (ImportRunId, MonthYear),
        CONSTRAINT CK_MonthlyDeviceAccess_Category CHECK (LEN(DeviceCategory) > 0),
        CONSTRAINT CK_MonthlyDeviceAccess_Counts CHECK (
            ActiveUsers >= 0 AND (Sessions IS NULL OR Sessions >= 0)
            AND (ScreenPageViews IS NULL OR ScreenPageViews >= 0)
        )
    );

    -- 1：ブラウザ別。デバイスやOSをディメンションに混ぜず別途取得する。
    CREATE TABLE dbo.MonthlyBrowserAccess (
        MonthYear char(7) NOT NULL,
        Browser nvarchar(128) COLLATE Latin1_General_100_BIN2 NOT NULL,
        ActiveUsers bigint NOT NULL,
        Sessions bigint NULL,
        ScreenPageViews bigint NULL,
        ImportRunId bigint NOT NULL,
        CONSTRAINT PK_MonthlyBrowserAccess PRIMARY KEY CLUSTERED (MonthYear, Browser),
        CONSTRAINT FK_MonthlyBrowserAccess_Run FOREIGN KEY (ImportRunId, MonthYear)
            REFERENCES dbo.AnalyticsImportRuns (ImportRunId, MonthYear),
        CONSTRAINT CK_MonthlyBrowserAccess_Browser CHECK (LEN(Browser) > 0),
        CONSTRAINT CK_MonthlyBrowserAccess_Counts CHECK (
            ActiveUsers >= 0 AND (Sessions IS NULL OR Sessions >= 0)
            AND (ScreenPageViews IS NULL OR ScreenPageViews >= 0)
        )
    );

    -- 1：OS別。GA4 operatingSystem。
    CREATE TABLE dbo.MonthlyOSAccess (
        MonthYear char(7) NOT NULL,
        OperatingSystem nvarchar(128) COLLATE Latin1_General_100_BIN2 NOT NULL,
        ActiveUsers bigint NOT NULL,
        Sessions bigint NULL,
        ScreenPageViews bigint NULL,
        ImportRunId bigint NOT NULL,
        CONSTRAINT PK_MonthlyOSAccess PRIMARY KEY CLUSTERED (MonthYear, OperatingSystem),
        CONSTRAINT FK_MonthlyOSAccess_Run FOREIGN KEY (ImportRunId, MonthYear)
            REFERENCES dbo.AnalyticsImportRuns (ImportRunId, MonthYear),
        CONSTRAINT CK_MonthlyOSAccess_OS CHECK (LEN(OperatingSystem) > 0),
        CONSTRAINT CK_MonthlyOSAccess_Counts CHECK (
            ActiveUsers >= 0 AND (Sessions IS NULL OR Sessions >= 0)
            AND (ScreenPageViews IS NULL OR ScreenPageViews >= 0)
        )
    );

    -- 2：セッションの参照元。GA4 sessionSource + sessionMedium × sessions。
    CREATE TABLE dbo.MonthlyTrafficSources (
        MonthYear char(7) NOT NULL,
        SessionSource nvarchar(255) COLLATE Latin1_General_100_BIN2 NOT NULL,
        SessionMedium nvarchar(128) COLLATE Latin1_General_100_BIN2 NOT NULL,
        Sessions bigint NOT NULL,
        ActiveUsers bigint NULL,
        ImportRunId bigint NOT NULL,
        CONSTRAINT PK_MonthlyTrafficSources PRIMARY KEY CLUSTERED
            (MonthYear, SessionSource, SessionMedium),
        CONSTRAINT FK_MonthlyTrafficSources_Run FOREIGN KEY (ImportRunId, MonthYear)
            REFERENCES dbo.AnalyticsImportRuns (ImportRunId, MonthYear),
        CONSTRAINT CK_MonthlyTrafficSources_Source CHECK (LEN(SessionSource) > 0),
        CONSTRAINT CK_MonthlyTrafficSources_Medium CHECK (LEN(SessionMedium) > 0),
        CONSTRAINT CK_MonthlyTrafficSources_Counts CHECK (
            Sessions >= 0 AND (ActiveUsers IS NULL OR ActiveUsers >= 0)
        )
    );

    -- 2：月別検索キーワード。Search Console dimensions=[query], aggregationType=byProperty。
    -- 対象はweb/image/video/news。Discover・Google Newsは別レポートにする。
    CREATE TABLE dbo.SearchQueryMonthly (
        SiteId bigint NOT NULL,
        MonthYear char(7) NOT NULL,
        SearchType varchar(16) COLLATE Latin1_General_100_BIN2 NOT NULL
            CONSTRAINT DF_SearchQueryMonthly_Type DEFAULT 'web',
        QueryId bigint NOT NULL,
        Clicks bigint NOT NULL,
        Impressions bigint NOT NULL,
        AveragePosition decimal(18,6) NULL,
        ImportRunId bigint NOT NULL,
        CONSTRAINT PK_SearchQueryMonthly PRIMARY KEY CLUSTERED
            (SiteId, MonthYear, SearchType, QueryId),
        CONSTRAINT FK_SearchQueryMonthly_Site FOREIGN KEY (SiteId)
            REFERENCES dbo.SearchConsoleSites (SiteId),
        CONSTRAINT FK_SearchQueryMonthly_Query FOREIGN KEY (QueryId)
            REFERENCES dbo.SearchConsoleQueries (QueryId),
        CONSTRAINT FK_SearchQueryMonthly_Run FOREIGN KEY (ImportRunId, MonthYear, SiteId)
            REFERENCES dbo.AnalyticsImportRuns (ImportRunId, MonthYear, SiteId),
        CONSTRAINT CK_SearchQueryMonthly_Type CHECK (SearchType IN ('web', 'image', 'video', 'news')),
        CONSTRAINT CK_SearchQueryMonthly_Counts CHECK (Clicks >= 0 AND Impressions >= 0 AND Clicks <= Impressions),
        CONSTRAINT CK_SearchQueryMonthly_Position CHECK (
            (Impressions = 0 AND AveragePosition IS NULL)
            OR (Impressions > 0 AND AveragePosition IS NOT NULL AND AveragePosition >= 1)
        )
    );

    -- 3：記事別PV。全ページを保存し、順位・増減はSELECTで計算する。
    CREATE TABLE dbo.MonthlyPageViews (
        MonthYear char(7) NOT NULL,
        PageId bigint NOT NULL,
        PageViews bigint NOT NULL,
        ImportRunId bigint NOT NULL,
        CONSTRAINT PK_MonthlyPageViews PRIMARY KEY CLUSTERED (MonthYear, PageId),
        CONSTRAINT FK_MonthlyPageViews_Page FOREIGN KEY (PageId)
            REFERENCES dbo.AnalyticsPages (PageId),
        CONSTRAINT FK_MonthlyPageViews_Run FOREIGN KEY (ImportRunId, MonthYear)
            REFERENCES dbo.AnalyticsImportRuns (ImportRunId, MonthYear),
        CONSTRAINT CK_MonthlyPageViews_Count CHECK (PageViews >= 0)
    );
    CREATE INDEX IX_MonthlyPageViews_Top
        ON dbo.MonthlyPageViews (MonthYear, PageViews DESC, PageId)
        INCLUDE (ImportRunId);

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    THROW;
END CATCH;
