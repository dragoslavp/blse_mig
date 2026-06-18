USE [FineraBLSE];
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @BureauId uniqueidentifier = 'a7452fdd-d604-4a2c-baba-b46500b98afd'; -- Biro
DECLARE @CountryId uniqueidentifier = '399d5aa4-fb3d-4a04-a4f4-b46500b99ee9'; -- Bosna i Hercegovina
DECLARE @ChangedBy nvarchar(100) = N'migration';

BEGIN TRY
    BEGIN TRANSACTION;

    IF NOT EXISTS (
        SELECT 1
        FROM grg.Bureau
        WHERE BureauId = @BureauId
          AND Deleted = 0
    )
    BEGIN
        THROW 51000, 'BureauId parameter does not reference an active grg.Bureau row.', 1;
    END;

    IF NOT EXISTS (
        SELECT 1
        FROM grg.Country
        WHERE CountryId = @CountryId
          AND Deleted = 0
    )
    BEGIN
        THROW 51001, 'CountryId parameter does not reference an active grg.Country row.', 1;
    END;

    DECLARE @FirmaCount int;
    SELECT @FirmaCount = COUNT(*) FROM mig.FIRMA;

    IF @FirmaCount <> 1
    BEGIN
        THROW 51002, 'Expected exactly one row in mig.FIRMA.', 1;
    END;

    DECLARE
        @Name nvarchar(255),
        @Code nvarchar(50) = NULL,
        @Uid nvarchar(50),
        @Address nvarchar(50),
        @Phone nvarchar(50),
        @Fax nvarchar(255),
        @Email nvarchar(50),
        @IsVatPayer bit,
        @AuthorisedPerson nvarchar(50),
        @LogoFile varbinary(max),
        @LogoName nvarchar(50) = NULL,
        @Place nvarchar(50),
        @WebAddress nvarchar(50),
        @SubjectNumber nvarchar(50),
        @StatisticNumber nvarchar(50),
        @TIN nvarchar(50),
        @ExistingCompanyId uniqueidentifier,
        @CompanyId uniqueidentifier,
        @Action nvarchar(10);

    SELECT
        @Name = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), FRM))), N''), 255),
        @Uid = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), jib))), N''), 50),
        @Address = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), ULICA))), N''), 50),
        @Phone = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), TELEFON))), N''), 50),
        @Fax = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), FAX))), N''), 255),
        @Email = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), email))), N''), 50),
        @IsVatPayer = ISNULL(VATSystemMember, CONVERT(bit, 0)),
        @AuthorisedPerson = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), Direktor))), N''), 50),
        @LogoFile = logo,
        @Place = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), MJESTO))), N''), 50),
        @WebAddress = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), www))), N''), 50),
        @SubjectNumber = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), Ulozak))), N''), 50),
        @StatisticNumber = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), MAT_BROJ))), N''), 50),
        @TIN = LEFT(NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), FbiHJIB))), N''), 50)
    FROM mig.FIRMA;

    IF @Name IS NULL
    BEGIN
        THROW 51003, 'mig.FIRMA.FRM is required because it maps to grg.Company.Name.', 1;
    END;

    IF @Uid IS NOT NULL
    BEGIN
        SELECT @ExistingCompanyId = CompanyId
        FROM grg.Company
        WHERE Uid = @Uid
          AND Deleted = 0;
    END;

    IF @ExistingCompanyId IS NULL
    BEGIN
        IF (
            SELECT COUNT(*)
            FROM grg.Company
            WHERE Name = @Name
              AND Deleted = 0
        ) > 1
        BEGIN
            THROW 51004, 'More than one active grg.Company row matches mig.FIRMA.FRM.', 1;
        END;

        SELECT @ExistingCompanyId = CompanyId
        FROM grg.Company
        WHERE Name = @Name
          AND Deleted = 0;
    END;

    IF @ExistingCompanyId IS NOT NULL
    BEGIN
        UPDATE grg.Company
        SET
            BureauId = @BureauId,
            CountryId = @CountryId,
            Name = @Name,
            Code = @Code,
            Uid = @Uid,
            Address = @Address,
            Phone = @Phone,
            Fax = @Fax,
            Email = @Email,
            IsVatPayer = @IsVatPayer,
            AuthorisedPerson = @AuthorisedPerson,
            LogoFile = @LogoFile,
            LogoName = @LogoName,
            Place = @Place,
            WebAddress = @WebAddress,
            SubjectNumber = @SubjectNumber,
            StatisticNumber = @StatisticNumber,
            TIN = @TIN,
            ChangedBy = @ChangedBy,
            ChangedTime = SYSDATETIME(),
            RowVersion = RowVersion + 1,
            Deleted = 0,
            IndustrySectorTypeId = NULL
        WHERE CompanyId = @ExistingCompanyId;

        SET @CompanyId = @ExistingCompanyId;
        SET @Action = N'UPDATE';
    END
    ELSE
    BEGIN
        SET @CompanyId = NEWID();

        INSERT INTO grg.Company (
            CompanyId,
            BureauId,
            CountryId,
            Name,
            Code,
            Uid,
            Address,
            Phone,
            Fax,
            Email,
            IsVatPayer,
            AuthorisedPerson,
            LogoFile,
            LogoName,
            Place,
            WebAddress,
            SubjectNumber,
            StatisticNumber,
            TIN,
            ChangedBy,
            ChangedTime,
            RowVersion,
            ChangeHistory,
            Deleted,
            IndustrySectorTypeId
        )
        VALUES (
            @CompanyId,
            @BureauId,
            @CountryId,
            @Name,
            @Code,
            @Uid,
            @Address,
            @Phone,
            @Fax,
            @Email,
            @IsVatPayer,
            @AuthorisedPerson,
            @LogoFile,
            @LogoName,
            @Place,
            @WebAddress,
            @SubjectNumber,
            @StatisticNumber,
            @TIN,
            @ChangedBy,
            SYSDATETIME(),
            1,
            NULL,
            0,
            NULL
        );

        SET @Action = N'INSERT';
    END;

    COMMIT TRANSACTION;

    SELECT
        @Action AS MigrationAction,
        CompanyId,
        BureauId,
        CountryId,
        Name,
        Code,
        Uid,
        TIN,
        RowVersion,
        Deleted
    FROM grg.Company
    WHERE CompanyId = @CompanyId;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0
    BEGIN
        ROLLBACK TRANSACTION;
    END;

    THROW;
END CATCH;
