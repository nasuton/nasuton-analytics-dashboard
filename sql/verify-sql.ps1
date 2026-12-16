# Windows PowerShell 5.1 / Visual Studio SQL tooling.
# Offline validation only: no database connection or schema changes.
param(
    [string]$DacDirectory = 'C:\Program Files\Microsoft Visual Studio\2022\Community\Common7\IDE\Extensions\Microsoft\SQLDB\DAC'
)
$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $DacDirectory 'Microsoft.SqlServer.TransactSql.ScriptDom.dll')
$taskParser = New-Object Microsoft.SqlServer.TransactSql.ScriptDom.TSql130Parser($true)
$taskCreateFragment = $null
foreach ($taskFile in @('001-create-analytics-tables.sql', '002-analytics-select-examples.sql')) {
    $taskReader = New-Object System.IO.StringReader([System.IO.File]::ReadAllText((Join-Path $PSScriptRoot $taskFile)))
    $taskErrors = $null
    try {
        $taskFragment = $taskParser.Parse($taskReader, [ref]$taskErrors)
    } finally {
        $taskReader.Dispose()
    }
    if ($taskErrors.Count -gt 0) {
        $taskErrors | ForEach-Object { Write-Output "$taskFile line=$($_.Line) column=$($_.Column) $($_.Message)" }
        throw "SQL syntax validation failed: $taskFile"
    }
    Write-Output "$taskFile : SQL Server 2016 syntax OK"
    if ($taskFile -eq '001-create-analytics-tables.sql') { $taskCreateFragment = $taskFragment }
}
$taskTry = $taskCreateFragment.Batches[0].Statements | Where-Object { $_ -is [Microsoft.SqlServer.TransactSql.ScriptDom.TryCatchStatement] }
$taskTables = @($taskTry.TryStatements.Statements | Where-Object {
    $_ -is [Microsoft.SqlServer.TransactSql.ScriptDom.CreateTableStatement]
})
$taskIndexes = @($taskTry.TryStatements.Statements | Where-Object {
    $_ -is [Microsoft.SqlServer.TransactSql.ScriptDom.CreateIndexStatement]
})
if ($taskTables.Count -ne 10 -or $taskIndexes.Count -ne 2) {
    throw 'Expected 10 tables and 2 indexes.'
}
$taskTableNames = @($taskTables | ForEach-Object { $_.SchemaObjectName.BaseIdentifier.Value })
foreach ($taskTable in $taskTables) {
    foreach ($taskConstraint in $taskTable.Definition.TableConstraints) {
        if ($taskConstraint -is [Microsoft.SqlServer.TransactSql.ScriptDom.ForeignKeyConstraintDefinition]) {
            $taskTargetName = $taskConstraint.ReferenceTableName.BaseIdentifier.Value
            if ($taskTargetName -notin $taskTableNames) { throw "Missing referenced table: $taskTargetName" }
        }
    }
}
Write-Output 'Definitions checked: 10 tables, 2 indexes, all foreign-key target tables present.'
