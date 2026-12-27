@{
    Severity     = @('Error', 'Warning', 'Information')
    ExcludeRules = @(
        'PSUseBOMForUnicodeEncodedFile'                 # PowerShell 7 だけで使うため、BOM は付けない
        'PSUseShouldProcessForStateChangingFunctions'   # 予行はスクリプトの -DryRun で行う
    )
}
