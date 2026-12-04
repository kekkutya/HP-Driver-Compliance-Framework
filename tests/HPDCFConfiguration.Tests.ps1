BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\Automation\HPDCFConfiguration.psm1'
    Import-Module -Name $modulePath -Force -ErrorAction Stop
}

Describe 'ConvertTo-HPDCFExcludedSoftPaqs' {
    It 'returns the built-in default when the configured value is null' {
        $result = @(ConvertTo-HPDCFExcludedSoftPaqs -Value $null -DefaultValue @('111111', '222222'))

        $result.Count | Should -Be 2
        $result[0] | Should -Be '111111'
        $result[1] | Should -Be '222222'
    }

    It 'returns the built-in default when the configured value is whitespace' {
        $result = @(ConvertTo-HPDCFExcludedSoftPaqs -Value '   ' -DefaultValue @('123456'))

        $result.Count | Should -Be 1
        $result[0] | Should -Be '123456'
    }

    It 'trims entries and removes an optional case-insensitive sp prefix' {
        $result = @(ConvertTo-HPDCFExcludedSoftPaqs -Value ' sp123456, SP234567, 345678 ')

        $result.Count | Should -Be 3
        $result[0] | Should -Be '123456'
        $result[1] | Should -Be '234567'
        $result[2] | Should -Be '345678'
    }

    It 'ignores empty entries and removes duplicates after normalization' {
        $result = @(ConvertTo-HPDCFExcludedSoftPaqs -Value ',sp123456,, 123456, SP234567,')

        $result.Count | Should -Be 2
        $result[0] | Should -Be '123456'
        $result[1] | Should -Be '234567'
    }

    It 'returns an empty list when every entry is empty' {
        $result = @(ConvertTo-HPDCFExcludedSoftPaqs -Value ', ,')

        $result.Count | Should -Be 0
    }

    It 'preserves leading zeroes in numeric IDs' {
        $result = @(ConvertTo-HPDCFExcludedSoftPaqs -Value 'sp001234')

        $result.Count | Should -Be 1
        $result[0] | Should -Be '001234'
    }

    It 'rejects a non-numeric entry' {
        { ConvertTo-HPDCFExcludedSoftPaqs -Value '123abc' } |
            Should -Throw '*Invalid ExcludeSoftPaqs entry*'
    }

    It 'rejects an entry with embedded whitespace' {
        { ConvertTo-HPDCFExcludedSoftPaqs -Value '12 34' } |
            Should -Throw '*Invalid ExcludeSoftPaqs entry*'
    }

    It 'rejects an sp prefix without a numeric ID' {
        { ConvertTo-HPDCFExcludedSoftPaqs -Value 'sp' } |
            Should -Throw '*Invalid ExcludeSoftPaqs entry*'
    }
}

Describe 'Get-HPDCFDeployableSoftPaqs' {
    It 'reapplies current exclusions to the original frozen snapshot list' {
        $result = @(
            Get-HPDCFDeployableSoftPaqs `
                -SoftPaqs @('111111', '222222', '333333') `
                -ExcludedSoftPaqs @('222222')
        )

        $result.Count | Should -Be 2
        $result | Should -Contain '111111'
        $result | Should -Contain '333333'
        $result | Should -Not -Contain '222222'
    }

    It 'returns an empty list when every SoftPaq is excluded' {
        $result = @(
            Get-HPDCFDeployableSoftPaqs `
                -SoftPaqs @('111111', '222222') `
                -ExcludedSoftPaqs @('111111', '222222')
        )

        $result.Count | Should -Be 0
    }

    It 'restores previously excluded SoftPaqs when the current exclusion list no longer contains them' {
        $result = @(
            Get-HPDCFDeployableSoftPaqs `
                -SoftPaqs @('111111', '222222') `
                -ExcludedSoftPaqs @('333333')
        )

        $result.Count | Should -Be 2
        $result | Should -Contain '111111'
        $result | Should -Contain '222222'
    }

    It 'matches exclusions when either input uses an optional sp prefix' {
        $result = @(
            Get-HPDCFDeployableSoftPaqs `
                -SoftPaqs @(' SP111111 ', 'sp222222', ' sp333333 ') `
                -ExcludedSoftPaqs @('111111', ' Sp222222 ')
        )

        $result.Count | Should -Be 1
        $result[0] | Should -Be '333333'
    }

    It 'preserves leading zeroes while normalizing prefixed SoftPaq IDs' {
        $result = @(
            Get-HPDCFDeployableSoftPaqs `
                -SoftPaqs @('sp001234', '000567') `
                -ExcludedSoftPaqs @('001234')
        )

        $result.Count | Should -Be 1
        $result[0] | Should -Be '000567'
    }
}
