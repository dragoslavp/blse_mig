USE [FineraBLSE];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET QUOTED_IDENTIFIER ON;
SET NUMERIC_ROUNDABORT OFF;

DECLARE @ChangedBy nvarchar(100) = N'migration';
DECLARE @AccountingPlanId uniqueidentifier;
DECLARE @AccountingPlanCount int;

BEGIN TRY
    BEGIN TRANSACTION;

    SELECT
        @AccountingPlanCount = COUNT(*),
        @AccountingPlanId = MAX(AccountingPlanId)
    FROM crg.AccountingPlan
    WHERE Name = N'KONTNI PLAN'
      AND Deleted = 0;

    IF @AccountingPlanCount <> 1
    BEGIN
        THROW 51100, 'Expected exactly one active crg.AccountingPlan row named KONTNI PLAN.', 1;
    END;

    IF OBJECT_ID('tempdb..#PlanSource') IS NOT NULL
    BEGIN
        DROP TABLE #PlanSource;
    END;

    CREATE TABLE #PlanSource (
        Code nvarchar(20) NULL,
        Name nvarchar(max) NULL,
        IsPartyAssociated bit NOT NULL,
        HasJournalLink bit NOT NULL
    );

    INSERT INTO #PlanSource (
        Code,
        Name,
        IsPartyAssociated,
        HasJournalLink
    )
    SELECT
        LTRIM(RTRIM(CONVERT(nvarchar(20), KONTO))) AS Code,
        LTRIM(RTRIM(CONVERT(nvarchar(max), NAZIV))) AS Name,
        ISNULL(Partneri, CONVERT(bit, 0)) AS IsPartyAssociated,
        ISNULL(OtvoreneStavke, CONVERT(bit, 0)) AS HasJournalLink
    FROM [mig].[PLAN];

    IF EXISTS (
        SELECT 1
        FROM #PlanSource
        WHERE Code IS NULL
           OR Code = N''
    )
    BEGIN
        THROW 51101, 'mig.PLAN.KONTO is required and cannot be empty.', 1;
    END;

    IF EXISTS (
        SELECT 1
        FROM #PlanSource
        WHERE Name IS NULL
           OR Name = N''
    )
    BEGIN
        THROW 51102, 'mig.PLAN.NAZIV is required and cannot be empty.', 1;
    END;

    IF EXISTS (
        SELECT 1
        FROM #PlanSource
        WHERE LEN(Name) > 255
    )
    BEGIN
        SELECT
            Code,
            LEN(Name) AS NameLength,
            Name
        FROM #PlanSource
        WHERE LEN(Name) > 255
        ORDER BY Code;

        THROW 51105, 'mig.PLAN.NAZIV cannot exceed 255 characters for crg.AccountingPlanAccount.Name.', 1;
    END;

    IF EXISTS (
        SELECT 1
        FROM #PlanSource
        GROUP BY Code
        HAVING COUNT(*) > 1
    )
    BEGIN
        SELECT
            Code,
            COUNT(*) AS DuplicateCount
        FROM #PlanSource
        GROUP BY Code
        HAVING COUNT(*) > 1
        ORDER BY Code;

        THROW 51103, 'mig.PLAN.KONTO must be unique.', 1;
    END;

    IF OBJECT_ID('tempdb..#ResolvedPlanSource') IS NOT NULL
    BEGIN
        DROP TABLE #ResolvedPlanSource;
    END;

    CREATE TABLE #ResolvedPlanSource (
        Code nvarchar(20) NOT NULL,
        Name nvarchar(255) NOT NULL,
        IsPartyAssociated bit NOT NULL,
        HasJournalLink bit NOT NULL,
        AccountingPlanClassId uniqueidentifier NULL,
        ClassCode nvarchar(20) NULL,
        MatchType nvarchar(20) NULL
    );

    INSERT INTO #ResolvedPlanSource (
        Code,
        Name,
        IsPartyAssociated,
        HasJournalLink,
        AccountingPlanClassId,
        ClassCode,
        MatchType
    )
    SELECT
        src.Code,
        src.Name,
        src.IsPartyAssociated,
        src.HasJournalLink,
        cls.AccountingPlanClassId,
        cls.Code AS ClassCode,
        cls.MatchType
    FROM #PlanSource src
    OUTER APPLY (
        SELECT TOP (1)
            apc.AccountingPlanClassId,
            apc.Code,
            CASE
                WHEN apc.Code = LEFT(src.Code, 3) THEN N'3-digit'
                WHEN apc.Code = LEFT(src.Code, 2) THEN N'2-digit'
                ELSE N'prefix'
            END AS MatchType,
            CASE
                WHEN apc.Code = LEFT(src.Code, 3) THEN 1
                WHEN apc.Code = LEFT(src.Code, 2) THEN 2
                ELSE 3
            END AS MatchPriority
        FROM crg.AccountingPlanClass apc
        WHERE apc.AccountingPlanId = @AccountingPlanId
          AND apc.Deleted = 0
          AND apc.Code IS NOT NULL
          AND apc.Code <> N''
          AND (
              apc.Code = LEFT(src.Code, 3)
              OR apc.Code = LEFT(src.Code, 2)
              OR (
                  LEN(apc.Code) <= LEN(src.Code)
                  AND LEFT(src.Code, LEN(apc.Code)) = apc.Code
              )
          )
        ORDER BY
            MatchPriority,
            LEN(apc.Code) DESC,
            apc.Code DESC
    ) cls;

    IF EXISTS (
        SELECT 1
        FROM #ResolvedPlanSource
        WHERE AccountingPlanClassId IS NULL
    )
    BEGIN
        SELECT
            Code,
            Name
        FROM #ResolvedPlanSource
        WHERE AccountingPlanClassId IS NULL
        ORDER BY Code;

        THROW 51104, 'Every mig.PLAN row must resolve to an accounting plan class.', 1;
    END;

    DECLARE @MergeResult TABLE (
        MigrationAction nvarchar(10) NOT NULL,
        AccountingPlanAccountId uniqueidentifier NOT NULL,
        Code nvarchar(20) NOT NULL,
        ClassCode nvarchar(20) NOT NULL
    );

    MERGE crg.AccountingPlanAccount AS target
    USING #ResolvedPlanSource AS source
        ON target.AccountingPlanId = @AccountingPlanId
       AND target.Code = source.Code
    WHEN MATCHED THEN
        UPDATE SET
            AccountingPlanClassId = source.AccountingPlanClassId,
            PositiveFxDifferenceAccountId = NULL,
            NegativeFxDifferenceAccountId = NULL,
            AccrualAccountId = NULL,
            Name = source.Name,
            IsPartyAssociated = source.IsPartyAssociated,
            HasForeignCurrency = CONVERT(bit, 0),
            RevalorizeCurrencyValue = NULL,
            DefaultEntryDescription = NULL,
            ExternalReference = 0,
            ChangedBy = @ChangedBy,
            ChangedTime = SYSDATETIME(),
            RowVersion = target.RowVersion + 1,
            ChangeHistory = NULL,
            Deleted = 0,
            HasJournalLink = source.HasJournalLink,
            AutomaticDataProcessingCode = NULL
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (
            AccountingPlanAccountId,
            AccountingPlanId,
            AccountingPlanClassId,
            PositiveFxDifferenceAccountId,
            NegativeFxDifferenceAccountId,
            AccrualAccountId,
            Code,
            Name,
            IsPartyAssociated,
            HasForeignCurrency,
            RevalorizeCurrencyValue,
            DefaultEntryDescription,
            ExternalReference,
            ChangedBy,
            ChangedTime,
            RowVersion,
            ChangeHistory,
            Deleted,
            HasJournalLink,
            AutomaticDataProcessingCode
        )
        VALUES (
            NEWID(),
            @AccountingPlanId,
            source.AccountingPlanClassId,
            NULL,
            NULL,
            NULL,
            source.Code,
            source.Name,
            source.IsPartyAssociated,
            CONVERT(bit, 0),
            NULL,
            NULL,
            0,
            @ChangedBy,
            SYSDATETIME(),
            1,
            NULL,
            0,
            source.HasJournalLink,
            NULL
        )
    OUTPUT
        $action,
        inserted.AccountingPlanAccountId,
        inserted.Code,
        source.ClassCode
    INTO @MergeResult (
        MigrationAction,
        AccountingPlanAccountId,
        Code,
        ClassCode
    );

    COMMIT TRANSACTION;

    SELECT
        MigrationAction,
        COUNT(*) AS AccountCount
    FROM @MergeResult
    GROUP BY MigrationAction
    ORDER BY MigrationAction;

    SELECT
        MatchType,
        ClassCode,
        COUNT(*) AS AccountCount
    FROM #ResolvedPlanSource
    GROUP BY MatchType, ClassCode
    ORDER BY
        CASE MatchType
            WHEN N'3-digit' THEN 1
            WHEN N'2-digit' THEN 2
            ELSE 3
        END,
        ClassCode;

    SELECT
        apa.AccountingPlanAccountId,
        apa.AccountingPlanId,
        apa.AccountingPlanClassId,
        rps.ClassCode,
        apa.Code,
        apa.Name,
        apa.IsPartyAssociated,
        apa.HasForeignCurrency,
        apa.HasJournalLink,
        apa.ExternalReference,
        apa.RowVersion,
        apa.Deleted
    FROM crg.AccountingPlanAccount apa
    INNER JOIN #ResolvedPlanSource rps
        ON rps.Code = apa.Code
    WHERE apa.AccountingPlanId = @AccountingPlanId
    ORDER BY apa.Code;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0
    BEGIN
        ROLLBACK TRANSACTION;
    END;

    THROW;
END CATCH;
