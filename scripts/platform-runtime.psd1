# SPDX-FileCopyrightText: 2026 SyuanTsai
# SPDX-License-Identifier: Apache-2.0

@{
    RootModule = 'platform-runtime.psm1'
    ModuleVersion = '1.0.0'
    GUID = '896eea26-3fc0-4de1-bb21-6c2fb6a6c3ef'
    Author = 'SyuanTsai-AI-Instructions contributors'
    Copyright = 'Copyright 2026 SyuanTsai. Licensed under Apache-2.0.'
    Description = 'Fail-closed cross-platform capability and runtime adapter API.'
    PowerShellVersion = '7.0'
    CompatiblePSEditions = @('Core')
    FunctionsToExport = @(
        'Assert-PlatformRuntimeInventory',
        'Get-PlatformCapabilities',
        'Open-PlatformDirectory',
        'Open-PlatformFile',
        'Assert-PlatformFileIdentity',
        'Enter-PlatformLock',
        'Confirm-PlatformDirectoryDurability',
        'Publish-PlatformFile',
        'Remove-PlatformOwnedFile',
        'Get-PlatformDirectoryState',
        'Move-PlatformOwnedDirectory',
        'Remove-PlatformOwnedDirectoryTree',
        'Get-PlatformPermissions',
        'Set-PlatformPermissions',
        'Start-PlatformOwnedProcess',
        'Stop-PlatformOwnedProcess',
        'Resolve-PlatformPowerShell',
        'Assert-PlatformPowerShellRuntime',
        'Resolve-PlatformPhysicalPath',
        'Initialize-PlatformAuthorityPester',
        'Assert-PlatformAuthorityPester',
        'New-PlatformPrivateRoot',
        'Invoke-PlatformPreparationCommand',
        'Initialize-PlatformPester',
        'Set-PlatformProcessEnvironment'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
    FileList = @(
        'platform-runtime.psd1',
        'platform-runtime.psm1',
        'installer-safe-mutation.psm1',
        'WindowsDacl.psm1',
        'platform/PlatformNative.cs',
        'platform/UnixNative.cs',
        'platform/WindowsNative.cs',
        'platform/WindowsInstallerMutation.cs',
        'platform/OwnedProcess.cs',
        'platform/UnixProcess.cs',
        'platform/WindowsProcess.cs',
        'platform/Unix.psm1',
        'platform/RuntimePreparation.psm1',
        'platform/Windows.psm1',
        'platform/Linux.psm1',
        'platform/MacOS.psm1',
        'Resolve-StandardValidationTool.ps1'
    )
    PrivateData = @{
        PSData = @{
            Tags = @('platform','runtime','capability')
            LicenseUri = 'https://www.apache.org/licenses/LICENSE-2.0'
        }
        PlatformRuntime = @{
            ApiVersion = '1.0'
            HashMode = 'sha256-utf8-lf'
            Inventory = @(
                @{ Path = 'platform/UnixNative.cs'; Sha256 = '8394fcccc82a841c165d61ec4f8d992ea175ef8e3b9f2de58a5ad808cd97c03a' },
                @{ Path = 'platform/WindowsNative.cs'; Sha256 = 'e5ad7bf408ceba24a02fe3b74b8cd79c5705052493750e2e0620afb8e034dd8e' },
                @{ Path = 'platform/WindowsInstallerMutation.cs'; Sha256 = '33ab81de28b483e7b6a4f0ac586c29262752b090a54315bb78bfe959488fcf5d' },
                @{ Path = 'platform/Unix.psm1'; Sha256 = '4dea3c5c79eac694ba9defa2906ff7d3fc118f538d3e5bdbb946ed91c57dcb25' },
                @{ Path = 'platform/RuntimePreparation.psm1'; Sha256 = '37bab975aff26a6f872c1718b648661dcd3841169cff290a81404364aa1d672b' },
                @{ Path = 'platform-runtime.psm1'; Sha256 = '61085990f7394b168694c92c8501fe472ce509942251ecd609068bf68b22695b' },
                @{ Path = 'installer-safe-mutation.psm1'; Sha256 = 'dc031edcc2f48968df83cd68ad52eacb7f7b05d3ca6a0cc622658cf6151c8293' },
                @{ Path = 'WindowsDacl.psm1'; Sha256 = 'ffa1f85d94bb6bce9bf8353f8c7733bdbe59880a3d0d075191938cc28aebb5f6' },
                @{ Path = 'platform/PlatformNative.cs'; Sha256 = 'f9da23bf3e6e3c8960b26d534e14873f6b4fc98b3d13f5b6cdfdd5f7716a4514' },
                @{ Path = 'platform/Windows.psm1'; Sha256 = '1d359dd4752597e44ebbdb12f1057e4696feb4d70084b1999b7fc69b14fadef2' },
                @{ Path = 'platform/Linux.psm1'; Sha256 = 'bc0aa76c8ac95e3ccafd5198173c01add5e30dbe6e2500c245edc84d3198bb07' },
                @{ Path = 'platform/MacOS.psm1'; Sha256 = '9a07e650127ef05a22969169a54af4bcb5eacb084f9dc47ad95e6d22050869af' },
                @{ Path = 'Resolve-StandardValidationTool.ps1'; Sha256 = '9982f4e6f5dc83801612c2e2a39777a9b4fd8858e5f983a7beec98ddb3930901' },
                @{ Path = 'platform/OwnedProcess.cs'; Sha256 = '738297b9e57baa5f4d8bd5885525b7263e1a1680449c65b291b60947a7655bbe' },
                @{ Path = 'platform/UnixProcess.cs'; Sha256 = 'cb4b0728439ae22451c27e1c05a64e053d3e6f94e04b50a7209a5734a4681aa7' },
                @{ Path = 'platform/WindowsProcess.cs'; Sha256 = '7b8a0cddd3b9809b861801fe1d6a618684e2ca6fa13f9334825c5c9da5b2d8d6' }
            )
        }
    }
}
