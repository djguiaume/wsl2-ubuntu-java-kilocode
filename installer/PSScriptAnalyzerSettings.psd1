@{
    # Used by: Invoke-ScriptAnalyzer -Path installer -Recurse -Settings installer/PSScriptAnalyzerSettings.psd1
    Severity     = @('Error', 'Warning', 'Information')
    ExcludeRules = @(
        # The installer is an interactive console tool: coloured status lines are its user interface
        # and are also written to the log file by Write-DevBoxLog.
        'PSAvoidUsingWriteHost'
    )
    Rules        = @{
        PSUseCompatibleSyntax = @{
            Enable         = $true
            TargetVersions = @('5.1', '7.4')
        }
        PSUseCompatibleCmdlets = @{
            Compatibility = @('desktop-5.1.14393.206-windows', 'core-6.1.0-windows')
        }
    }
}
