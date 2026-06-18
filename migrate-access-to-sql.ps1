param(
    [string]$AccessPath = "D:\projekti\blse_mig\Berza-2026.mdb",
    [string]$SqlServer = "localhost",
    [string]$Database = "FineraTestInterfin",
    [string]$Schema = "mig",
    [string]$LogPath = "D:\projekti\blse_mig\migration-log.txt",
    [int]$BatchSize = 5000
)

$ErrorActionPreference = "Stop"

function Write-Log {
    param([string]$Message)

    $line = "{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $Message
    Write-Host $line
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
}

function Quote-SqlName {
    param([string]$Name)
    return "[" + ($Name -replace "]", "]]") + "]"
}

function Quote-AccessName {
    param([string]$Name)
    return "[" + ($Name -replace "]", "]]") + "]"
}

function Get-Value {
    param($Row, [string]$ColumnName)

    if (-not $Row.Table.Columns.Contains($ColumnName)) {
        return $null
    }

    $value = $Row[$ColumnName]
    if ($null -eq $value -or $value -is [DBNull]) {
        return $null
    }

    return $value
}

function Get-BoolValue {
    param($Value, [bool]$Default = $false)

    if ($null -eq $Value -or $Value -is [DBNull]) {
        return $Default
    }

    if ($Value -is [bool]) {
        return $Value
    }

    return [System.Convert]::ToBoolean($Value)
}

function Get-SafeConstraintName {
    param(
        [string]$Prefix,
        [string]$TableName,
        [string]$Suffix = ""
    )

    $raw = "$Prefix`_$TableName"
    if ($Suffix) {
        $raw = "$raw`_$Suffix"
    }

    $safe = $raw -replace "[^A-Za-z0-9_]", "_"
    if ($safe.Length -gt 120) {
        $hashBytes = [System.Security.Cryptography.SHA1]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes($raw))
        $hash = -join ($hashBytes[0..3] | ForEach-Object { $_.ToString("x2") })
        $safe = $safe.Substring(0, 111) + "_" + $hash
    }

    return $safe
}

function Convert-AccessTypeToSqlType {
    param($Column)

    $dataType = [int](Get-Value $Column "DATA_TYPE")
    $length = Get-Value $Column "CHARACTER_MAXIMUM_LENGTH"
    $precision = Get-Value $Column "NUMERIC_PRECISION"
    $scale = Get-Value $Column "NUMERIC_SCALE"

    switch ($dataType) {
        2 { return "smallint" }
        3 { return "int" }
        4 { return "real" }
        5 { return "float" }
        6 { return "money" }
        7 { return "datetime2(0)" }
        11 { return "bit" }
        17 { return "tinyint" }
        72 { return "uniqueidentifier" }
        128 {
            if ($length -and [int]$length -gt 0 -and [int]$length -le 8000) {
                return "varbinary($([int]$length))"
            }
            return "varbinary(max)"
        }
        130 {
            if (-not $length -or [int]$length -le 0) {
                return "nvarchar(255)"
            }
            if ([int]$length -gt 4000) {
                return "nvarchar(max)"
            }
            return "nvarchar($([int]$length))"
        }
        131 {
            $p = if ($precision) { [int]$precision } else { 18 }
            $s = if ($scale) { [int]$scale } else { 4 }
            if ($p -lt 1) { $p = 18 }
            if ($p -gt 38) { $p = 38 }
            if ($s -lt 0) { $s = 0 }
            if ($s -gt $p) { $s = $p }
            return "decimal($p,$s)"
        }
        202 {
            if (-not $length -or [int]$length -le 0) {
                return "nvarchar(255)"
            }
            if ([int]$length -gt 4000) {
                return "nvarchar(max)"
            }
            return "nvarchar($([int]$length))"
        }
        203 { return "nvarchar(max)" }
        204 { return "varbinary(max)" }
        205 { return "varbinary(max)" }
        default {
            throw "Unsupported Access DATA_TYPE '$dataType' for $($Column.TABLE_NAME).$($Column.COLUMN_NAME)."
        }
    }
}

function Invoke-SqlNonQuery {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection,
        [string]$Sql
    )

    $command = $Connection.CreateCommand()
    $command.CommandTimeout = 0
    $command.CommandText = $Sql
    [void]$command.ExecuteNonQuery()
}

function Invoke-SqlScalar {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection,
        [string]$Sql
    )

    $command = $Connection.CreateCommand()
    $command.CommandTimeout = 0
    $command.CommandText = $Sql
    return $command.ExecuteScalar()
}

function Get-AccessSchemaTable {
    param(
        [System.Data.OleDb.OleDbConnection]$Connection,
        [Guid]$SchemaGuid
    )

    return $Connection.GetOleDbSchemaTable($SchemaGuid, $null)
}

function Group-RowsByTable {
    param($Rows)

    $result = @{}
    foreach ($row in $Rows) {
        $tableName = [string]$row.TABLE_NAME
        if (-not $result.ContainsKey($tableName)) {
            $result[$tableName] = New-Object System.Collections.ArrayList
        }
        [void]$result[$tableName].Add($row)
    }

    return $result
}

function Get-ColumnKey {
    param([string]$Name)

    $normalized = $Name.Normalize([System.Text.NormalizationForm]::FormD)
    $builder = New-Object System.Text.StringBuilder
    foreach ($ch in $normalized.ToCharArray()) {
        $category = [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch)
        if ($category -ne [System.Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$builder.Append($ch)
        }
    }

    return $builder.ToString().Normalize([System.Text.NormalizationForm]::FormC).ToUpperInvariant()
}

function Get-ColumnMaps {
    param($Columns)

    $used = @{}
    $result = New-Object System.Collections.ArrayList

    foreach ($column in ($Columns | Sort-Object ORDINAL_POSITION)) {
        $accessName = [string]$column.COLUMN_NAME
        $sqlName = $accessName
        $key = Get-ColumnKey $sqlName
        $counter = 2

        while ($used.ContainsKey($key)) {
            $sqlName = "$accessName`_$counter"
            $key = Get-ColumnKey $sqlName
            $counter++
        }

        $used[$key] = $true
        [void]$result.Add([pscustomobject]@{
            AccessName = $accessName
            SqlName = $sqlName
            Column = $column
        })
    }

    return @($result)
}

function Get-MappedSqlColumnName {
    param(
        [hashtable]$ColumnMapsByTable,
        [string]$TableName,
        [string]$AccessColumnName
    )

    if (-not $ColumnMapsByTable.ContainsKey($TableName)) {
        throw "No column map found for table '$TableName'."
    }

    foreach ($map in $ColumnMapsByTable[$TableName]) {
        if ([string]::Equals($map.AccessName, $AccessColumnName, [System.StringComparison]::Ordinal)) {
            return [string]$map.SqlName
        }
    }

    throw "No SQL column mapping found for '$TableName.$AccessColumnName'."
}

function Get-AccessCount {
    param(
        [System.Data.OleDb.OleDbConnection]$Connection,
        [string]$TableName
    )

    $command = $Connection.CreateCommand()
    $command.CommandText = "SELECT COUNT(*) FROM $(Quote-AccessName $TableName)"
    return [int64]$command.ExecuteScalar()
}

function Get-SqlCount {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection,
        [string]$SchemaName,
        [string]$TableName
    )

    return [int64](Invoke-SqlScalar $Connection "SELECT COUNT_BIG(*) FROM $(Quote-SqlName $SchemaName).$(Quote-SqlName $TableName);")
}

function Assert-ColumnExists {
    param(
        [hashtable]$ColumnsByTable,
        [string]$TableName,
        [string]$ColumnName
    )

    if (-not $ColumnsByTable.ContainsKey($TableName)) {
        return $false
    }

    foreach ($column in $ColumnsByTable[$TableName]) {
        if ([string]::Equals([string]$column.COLUMN_NAME, $ColumnName, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }

    return $false
}

if (-not (Test-Path -LiteralPath $AccessPath)) {
    throw "Access file not found: $AccessPath"
}

if (Test-Path -LiteralPath $LogPath) {
    Remove-Item -LiteralPath $LogPath -Force
}

Write-Log "Starting migration from '$AccessPath' to '$SqlServer.$Database.$Schema'."

$accessConnection = New-Object System.Data.OleDb.OleDbConnection("Provider=Microsoft.ACE.OLEDB.16.0;Data Source=$AccessPath;")
$sqlConnection = New-Object System.Data.SqlClient.SqlConnection("Server=$SqlServer;Database=$Database;Integrated Security=True;TrustServerCertificate=True;")

try {
    $accessConnection.Open()
    Write-Log "Connected to Access with Microsoft.ACE.OLEDB.16.0."

    $sqlConnection.Open()
    Write-Log "Connected to SQL Server with Windows authentication."

    $tables = @(Get-AccessSchemaTable $accessConnection ([System.Data.OleDb.OleDbSchemaGuid]::Tables) |
        Where-Object {
            $_.TABLE_TYPE -eq "TABLE" -and
            $_.TABLE_NAME -notlike "MSys*" -and
            $_.TABLE_NAME -notlike "~*"
        } |
        Sort-Object TABLE_NAME)

    if ($tables.Count -eq 0) {
        throw "No user-visible Access tables found."
    }

    $tableNames = @($tables | ForEach-Object { [string]$_.TABLE_NAME })
    Write-Log "Discovered $($tableNames.Count) Access tables."

    $allColumns = @(Get-AccessSchemaTable $accessConnection ([System.Data.OleDb.OleDbSchemaGuid]::Columns) |
        Where-Object { $tableNames -contains [string]$_.TABLE_NAME } |
        Sort-Object TABLE_NAME, ORDINAL_POSITION)
    $columnsByTable = Group-RowsByTable $allColumns
    $columnMapsByTable = @{}
    foreach ($tableName in $tableNames) {
        $columnMapsByTable[$tableName] = @(Get-ColumnMaps $columnsByTable[$tableName])
        foreach ($map in $columnMapsByTable[$tableName]) {
            if ($map.AccessName -ne $map.SqlName) {
                Write-Log "Renamed SQL column for collation uniqueness: $tableName.$($map.AccessName) -> $($map.SqlName)"
            }
        }
    }

    $primaryKeys = @(Get-AccessSchemaTable $accessConnection ([System.Data.OleDb.OleDbSchemaGuid]::Primary_Keys) |
        Where-Object { $tableNames -contains [string]$_.TABLE_NAME } |
        Sort-Object TABLE_NAME, ORDINAL)
    $primaryKeysByTable = Group-RowsByTable $primaryKeys

    Invoke-SqlNonQuery $sqlConnection "IF SCHEMA_ID(N$(($Schema -replace "'", "''") | ForEach-Object { "'$_'" })) IS NULL EXEC(N'CREATE SCHEMA $(Quote-SqlName $Schema)');"

    $nameList = ($tableNames | ForEach-Object { "N'$($_ -replace "'", "''")'" }) -join ","
    $dropForeignKeysSql = @"
DECLARE @sql nvarchar(max) = N'';
SELECT @sql += N'ALTER TABLE ' + QUOTENAME(SCHEMA_NAME(parent.schema_id)) + N'.' + QUOTENAME(parent.name) +
               N' DROP CONSTRAINT ' + QUOTENAME(fk.name) + N';' + CHAR(13)
FROM sys.foreign_keys fk
JOIN sys.tables parent ON parent.object_id = fk.parent_object_id
JOIN sys.tables referenced ON referenced.object_id = fk.referenced_object_id
WHERE (SCHEMA_NAME(parent.schema_id) = N'$($Schema -replace "'", "''")' AND parent.name IN ($nameList))
   OR (SCHEMA_NAME(referenced.schema_id) = N'$($Schema -replace "'", "''")' AND referenced.name IN ($nameList));
IF @sql <> N'' EXEC sp_executesql @sql;
"@
    Invoke-SqlNonQuery $sqlConnection $dropForeignKeysSql
    Write-Log "Dropped existing foreign keys that reference target tables."

    foreach ($tableName in ($tableNames | Sort-Object -Descending)) {
        Invoke-SqlNonQuery $sqlConnection "IF OBJECT_ID(N'$($Schema -replace "'", "''").$($tableName -replace "'", "''")', N'U') IS NOT NULL DROP TABLE $(Quote-SqlName $Schema).$(Quote-SqlName $tableName);"
        Write-Log "Dropped table if present: $Schema.$tableName"
    }

    foreach ($tableName in $tableNames) {
        if (-not $columnsByTable.ContainsKey($tableName)) {
            throw "Table '$tableName' has no column metadata."
        }

        $pkColumns = @()
        if ($primaryKeysByTable.ContainsKey($tableName)) {
            $pkColumns = @($primaryKeysByTable[$tableName] | Sort-Object ORDINAL | ForEach-Object { [string]$_.COLUMN_NAME })
        }

        $columnDefinitions = New-Object System.Collections.ArrayList
        foreach ($map in $columnMapsByTable[$tableName]) {
            $column = $map.Column
            $columnName = [string]$map.SqlName
            $accessColumnName = [string]$map.AccessName
            $sqlType = Convert-AccessTypeToSqlType $column
            $isNullable = $true
            if ($pkColumns -contains $accessColumnName) {
                $isNullable = $false
            }
            elseif (@(130, 202, 203) -contains [int](Get-Value $column "DATA_TYPE")) {
                $sqlType = "nvarchar(max)"
            }
            $nullSql = if ($isNullable) { "NULL" } else { "NOT NULL" }
            [void]$columnDefinitions.Add("    $(Quote-SqlName $columnName) $sqlType $nullSql")
        }

        if ($pkColumns.Count -gt 0) {
            $constraintName = Get-SafeConstraintName "PK" $tableName
            $pkSql = ($pkColumns | ForEach-Object { Quote-SqlName (Get-MappedSqlColumnName $columnMapsByTable $tableName $_) }) -join ", "
            [void]$columnDefinitions.Add("    CONSTRAINT $(Quote-SqlName $constraintName) PRIMARY KEY ($pkSql)")
        }

        $createSql = "CREATE TABLE $(Quote-SqlName $Schema).$(Quote-SqlName $tableName) (`r`n" +
            ($columnDefinitions -join ",`r`n") +
            "`r`n);"
        Invoke-SqlNonQuery $sqlConnection $createSql
        Write-Log "Created table: $Schema.$tableName"
    }

    foreach ($tableName in $tableNames) {
        $sourceCount = Get-AccessCount $accessConnection $tableName
        $selectCommand = New-Object System.Data.OleDb.OleDbCommand("SELECT * FROM $(Quote-AccessName $tableName)", $accessConnection)
        $reader = $selectCommand.ExecuteReader()

        try {
            $bulkCopy = New-Object System.Data.SqlClient.SqlBulkCopy($sqlConnection, [System.Data.SqlClient.SqlBulkCopyOptions]::KeepNulls, $null)
            $bulkCopy.DestinationTableName = "$(Quote-SqlName $Schema).$(Quote-SqlName $tableName)"
            $bulkCopy.BatchSize = $BatchSize
            $bulkCopy.BulkCopyTimeout = 0

            foreach ($map in $columnMapsByTable[$tableName]) {
                [void]$bulkCopy.ColumnMappings.Add([string]$map.AccessName, [string]$map.SqlName)
            }

            $bulkCopy.WriteToServer($reader)
        }
        finally {
            if ($reader) {
                $reader.Close()
            }
            if ($bulkCopy) {
                $bulkCopy.Close()
            }
        }

        $targetCount = Get-SqlCount $sqlConnection $Schema $tableName
        if ($sourceCount -ne $targetCount) {
            throw "Row count mismatch for '$tableName': Access=$sourceCount SQL=$targetCount"
        }
        Write-Log "Imported table: $Schema.$tableName ($targetCount rows)."
    }

    $fkRows = @(Get-AccessSchemaTable $accessConnection ([System.Data.OleDb.OleDbSchemaGuid]::Foreign_Keys) |
        Where-Object {
            $tableNames -contains [string]$_.PK_TABLE_NAME -and
            $tableNames -contains [string]$_.FK_TABLE_NAME
        })

    $fkGroups = $fkRows | Group-Object {
        $fkName = Get-Value $_ "FK_NAME"
        if (-not $fkName) {
            $fkName = "$($_.FK_TABLE_NAME)_$($_.PK_TABLE_NAME)"
        }
        "$($_.FK_TABLE_NAME)|$($_.PK_TABLE_NAME)|$fkName"
    }

    $fkCreated = 0
    $fkSkipped = 0
    foreach ($group in $fkGroups) {
        $rows = @($group.Group | Sort-Object ORDINAL)
        $first = $rows[0]
        $fkTable = [string]$first.FK_TABLE_NAME
        $pkTable = [string]$first.PK_TABLE_NAME
        $fkName = [string](Get-Value $first "FK_NAME")
        if (-not $fkName) {
            $fkName = Get-SafeConstraintName "FK" $fkTable $pkTable
        } else {
            $fkName = Get-SafeConstraintName "FK" $fkTable $fkName
        }

        $canCreate = $true
        foreach ($row in $rows) {
            if (-not (Assert-ColumnExists $columnsByTable ([string]$row.FK_TABLE_NAME) ([string]$row.FK_COLUMN_NAME)) -or
                -not (Assert-ColumnExists $columnsByTable ([string]$row.PK_TABLE_NAME) ([string]$row.PK_COLUMN_NAME))) {
                $canCreate = $false
            }
        }

        if (-not $canCreate) {
            Write-Log "Skipped FK '$fkName' because one or more columns are not present in target tables."
            $fkSkipped++
            continue
        }

        $fkColumns = ($rows | ForEach-Object { Quote-SqlName (Get-MappedSqlColumnName $columnMapsByTable ([string]$_.FK_TABLE_NAME) ([string]$_.FK_COLUMN_NAME)) }) -join ", "
        $pkColumns = ($rows | ForEach-Object { Quote-SqlName (Get-MappedSqlColumnName $columnMapsByTable ([string]$_.PK_TABLE_NAME) ([string]$_.PK_COLUMN_NAME)) }) -join ", "
        $fkSql = "ALTER TABLE $(Quote-SqlName $Schema).$(Quote-SqlName $fkTable) WITH CHECK ADD CONSTRAINT $(Quote-SqlName $fkName) FOREIGN KEY ($fkColumns) REFERENCES $(Quote-SqlName $Schema).$(Quote-SqlName $pkTable) ($pkColumns);"

        try {
            Invoke-SqlNonQuery $sqlConnection $fkSql
            $fkCreated++
            Write-Log "Created FK: $fkName"
        }
        catch {
            $fkSkipped++
            Write-Log "Skipped FK '$fkName': $($_.Exception.Message)"
        }
    }

    $sqlTableCount = [int](Invoke-SqlScalar $sqlConnection "SELECT COUNT(*) FROM sys.tables t JOIN sys.schemas s ON s.schema_id = t.schema_id WHERE s.name = N'$($Schema -replace "'", "''")' AND t.name IN ($nameList);")
    if ($sqlTableCount -ne $tableNames.Count) {
        throw "Expected $($tableNames.Count) SQL tables in schema '$Schema', found $sqlTableCount."
    }

    $pkCount = [int](Invoke-SqlScalar $sqlConnection "SELECT COUNT(*) FROM sys.key_constraints kc JOIN sys.tables t ON t.object_id = kc.parent_object_id JOIN sys.schemas s ON s.schema_id = t.schema_id WHERE kc.type = 'PK' AND s.name = N'$($Schema -replace "'", "''")' AND t.name IN ($nameList);")
    $expectedPkCount = @($primaryKeys | Group-Object TABLE_NAME).Count

    if ($pkCount -ne $expectedPkCount) {
        throw "Expected $expectedPkCount primary key constraints, found $pkCount."
    }

    Write-Log "Validation complete: $sqlTableCount tables, $pkCount primary keys, $fkCreated foreign keys created, $fkSkipped foreign keys skipped."
    Write-Log "Migration completed successfully."
}
finally {
    if ($accessConnection.State -ne [System.Data.ConnectionState]::Closed) {
        $accessConnection.Close()
    }
    if ($sqlConnection.State -ne [System.Data.ConnectionState]::Closed) {
        $sqlConnection.Close()
    }
}
