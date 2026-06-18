SELECT
*
FROM
mig.PARTNERI p
WHERE
1=1
--AND p.JIB='4401571310006'
AND p.NAZIV like '%RSRS%'
;

SELECT
*
FROM
mig.dnevnik
where
sifra='32418';



WITH P AS (
    SELECT
        LTRIM(RTRIM(CONVERT(nvarchar(20), SIFRA))) AS Sifra,
        LTRIM(RTRIM(CONVERT(nvarchar(255), JIB))) AS Jib,
        LTRIM(RTRIM(CONVERT(nvarchar(255), NAZIV))) AS Naziv,
        LTRIM(RTRIM(CONVERT(nvarchar(255), MJESTO))) AS Mjesto,
        grupa
    FROM mig.PARTNERI
),
D AS (
    SELECT
        LTRIM(RTRIM(CONVERT(nvarchar(20), SIFRA))) AS Sifra,
        COUNT(*) AS DnevnikRows,
        SUM(CASE WHEN ISNULL(DUGUJE, 0) <> 0 OR ISNULL(POTRAZUJE, 0) <> 0 THEN 1 ELSE 0 END) AS DnevnikNonZeroRows,
        SUM(CONVERT(decimal(19, 4), ISNULL(DUGUJE, 0))) AS TotalDuguje,
        SUM(CONVERT(decimal(19, 4), ISNULL(POTRAZUJE, 0))) AS TotalPotrazuje,
        MIN(DAT_DOK) AS MinDatDok,
        MAX(DAT_DOK) AS MaxDatDok
    FROM mig.dnevnik
    WHERE NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(max), SIFRA))), N'') IS NOT NULL
    GROUP BY LTRIM(RTRIM(CONVERT(nvarchar(20), SIFRA)))
),
JibDup AS (
    SELECT Jib
    FROM P
    WHERE NULLIF(Jib, N'') IS NOT NULL AND Jib <> N'-'
    GROUP BY Jib
    HAVING COUNT(*) > 1
),
Problem AS (
    SELECT
        P.Sifra, P.Naziv, P.Jib,
        CASE
            WHEN NULLIF(P.Jib, N'') IS NULL THEN N'EMPTY'
            WHEN P.Jib = N'-' THEN N'DASH'
            WHEN JibDup.Jib IS NOT NULL THEN N'DUPLICATE'
        END AS ProblemKind,
        P.Mjesto,
        P.grupa,
        gp.[Opis grupe] AS GrupaOpis
    FROM P
    LEFT JOIN JibDup ON JibDup.Jib = P.Jib
    LEFT JOIN [mig].[Grupe partnera] gp ON gp.Grupa = P.grupa
    WHERE NULLIF(P.Jib, N'') IS NULL OR P.Jib = N'-' OR JibDup.Jib IS NOT NULL
)
SELECT
    Problem.ProblemKind,
    Problem.Sifra,
    Problem.Naziv,
    Problem.Jib,
    Problem.Mjesto,
    Problem.grupa,
    Problem.GrupaOpis,
    D.DnevnikRows,
    D.DnevnikNonZeroRows,
    D.TotalDuguje,
    D.TotalPotrazuje,
    D.MinDatDok,
    D.MaxDatDok
FROM Problem
INNER JOIN D ON D.Sifra = Problem.Sifra
ORDER BY Problem.ProblemKind, Problem.Sifra;



SELECT *
FROM FineraBLSE.mig.Partneri
WHERE JIB IS NULL
   OR TRIM(JIB) = ''
   OR JIB = '-';

SELECT p.*
FROM mig.Partneri p
WHERE p.JIB IN (
    SELECT JIB
    FROM mig.Partneri
    WHERE JIB IS NOT NULL
      AND TRIM(JIB) NOT IN ('', '-')
    GROUP BY JIB
    HAVING COUNT(*) > 1
)
ORDER BY p.JIB;

SELECT p.*
FROM mig.Partneri p
WHERE (
       p.JIB IS NULL
       OR TRIM(p.JIB) = ''
       OR p.JIB = '-'
)
AND EXISTS (
    SELECT 1
    FROM mig.Dnevnik d
    WHERE d.SIFRA = p.SIFRA
);