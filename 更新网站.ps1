#Requires -Version 5.1
<#
.SYNOPSIS
    从 Obsidian 库同步公开笔记，并发布到 GitHub Pages。

.DESCRIPTION
    流程：检查分支 -> 从 Obsidian 库镜像到 content -> 处理首页 -> 本地构建预检
    -> 提交 content -> 与远端 v5 变基同步 -> 推送。

    整个库目录（默认 G:\MyDigitalGarden）都视为公开内容；
    .obsidian、.trash、.git、98.模板 以及系统垃圾文件不会同步。
    库里的 02.笔记\index.md 会被当作首页发布到站点根目录（content\index.md），
    不会在 02.笔记 下重复发布。若库根目录本身有 index.md，则优先使用根目录的版本。

.PARAMETER Source
    Obsidian 库目录，默认 G:\MyDigitalGarden。

.PARAMETER HomePage
    首页笔记在库中的相对路径，默认 02.笔记\index.md。设为空字符串则不映射。

.PARAMETER SkipBuild
    跳过本地 Quartz 构建预检。

.PARAMETER NoPause
    结束后不等待按键（命令行、计划任务等场景使用）。

.EXAMPLE
    .\更新网站.ps1
    .\更新网站.ps1 -SkipBuild -NoPause
#>
[CmdletBinding()]
param(
    [string]$Source = 'G:\MyDigitalGarden',
    [string]$HomePage = '02.笔记\index.md',
    [switch]$SkipBuild,
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'

$Project = $PSScriptRoot
$ContentDir = Join-Path $Project 'content'
$Branch = 'v5'
$Remote = 'origin'
$LogFile = Join-Path $Project 'publish.log'
$BuildLog = Join-Path $Project '.quartz-build.log'
$SiteUrl = 'https://fan-xinghui.github.io/MyDigitalGarden/'
$ExcludedDirs = @('.obsidian', '.trash', '.git', '98.模板')
$ExcludedFiles = @('.DS_Store', 'Thumbs.db', 'desktop.ini')

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch { }
}

function Invoke-GitStep {
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    Write-Log $Title
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & git @Arguments
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousEap
    }
    if ($code -ne 0) {
        throw "$Title 失败（git 退出码 $code）"
    }
}

$exitCode = 0

try {
    Write-Log '开始发布数字花园网站'

    if (-not (Test-Path -LiteralPath $Source -PathType Container)) {
        throw "找不到 Obsidian 库目录：$Source"
    }
    if (-not (Test-Path -LiteralPath $ContentDir)) {
        throw "找不到 content 目录：$ContentDir"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Project '.git'))) {
        throw "$Project 不是 Git 仓库"
    }
    Set-Location -LiteralPath $Project

    $currentBranch = (& git rev-parse --abbrev-ref HEAD | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        throw '无法获取当前 Git 分支'
    }
    if ($currentBranch -ne $Branch) {
        throw "当前分支是 $currentBranch，请先切换到 $Branch 分支后再发布"
    }

    Write-Log "同步公开笔记：$Source -> $ContentDir"
    $roboArgs = @($Source, $ContentDir, '/MIR', '/XD') + $ExcludedDirs + @('/XF') + $ExcludedFiles + @('/NDL', '/NJH', '/NJS', '/NP')
    & robocopy @roboArgs
    $roboCode = $LASTEXITCODE
    if ($roboCode -ge 8) {
        throw "同步失败（robocopy 退出码 $roboCode）"
    }
    Write-Log '同步完成'

    # 把库里的首页笔记映射到 content 根目录
    if ($HomePage) {
        $contentIndex = Join-Path $ContentDir 'index.md'
        if ($HomePage -eq 'index.md') {
            if (-not (Test-Path -LiteralPath $contentIndex -PathType Leaf)) {
                Write-Log '库根目录没有 index.md，站点将没有首页' 'WARN'
            }
        }
        else {
            $rootIndex = Join-Path $Source 'index.md'
            $homeSource = Join-Path $Source $HomePage
            if (Test-Path -LiteralPath $rootIndex -PathType Leaf) {
                Write-Log '库根目录存在 index.md，直接使用它作为首页'
            }
            elseif (Test-Path -LiteralPath $homeSource -PathType Leaf) {
                Copy-Item -LiteralPath $homeSource -Destination $contentIndex -Force
                $mirroredHome = Join-Path $ContentDir $HomePage
                if (Test-Path -LiteralPath $mirroredHome -PathType Leaf) {
                    Remove-Item -LiteralPath $mirroredHome -Force
                }
                Write-Log "首页：$HomePage -> content\index.md"
            }
            else {
                Write-Log "找不到首页笔记 $HomePage，站点可能没有首页" 'WARN'
            }
        }
    }

    Invoke-GitStep '暂存 content 目录中的变更' @('add', '-A', '--', 'content/')

    git diff --cached --quiet -- content/
    $diffCode = $LASTEXITCODE
    if ($diffCode -eq 0) {
        Write-Log 'content 没有变化，无需提交'
        $previousEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $aheadText = & git rev-list --count "$Remote/$Branch..HEAD" 2>$null
            $aheadCode = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $previousEap
        }
        if ($aheadCode -ne 0) {
            throw "无法读取本地未推送的提交（git 退出码 $aheadCode）"
        }
        $ahead = [int](($aheadText | Out-String).Trim())
        if ($ahead -gt 0) {
            Write-Log "发现 $ahead 个本地提交尚未推送，尝试补推"
            Invoke-GitStep '同步远端 v5（rebase）' @('pull', '--rebase', '--autostash', $Remote, $Branch)
            Invoke-GitStep '推送到 GitHub' @('push', $Remote, $Branch)
            Write-Log "补推完成。GitHub Actions 会自动构建并部署，稍后可访问：$SiteUrl"
        }
        else {
            Write-Log '没有需要发布的变更或提交'
        }
    }
    elseif ($diffCode -eq 1) {
        if (-not $SkipBuild) {
            Write-Log '本地构建预检（npx quartz build，约需 30 秒）'
            $buildProc = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', 'npx quartz build > .quartz-build.log 2>&1' -WorkingDirectory $Project -NoNewWindow -Wait -PassThru
            if ($buildProc.ExitCode -ne 0) {
                if (Test-Path -LiteralPath $BuildLog) {
                    Get-Content -LiteralPath $BuildLog -Encoding UTF8 -Tail 30 | ForEach-Object { Write-Host $_ }
                }
                throw "本地构建失败（退出码 $($buildProc.ExitCode)），完整日志见 .quartz-build.log"
            }
            if (Test-Path -LiteralPath $BuildLog) {
                $buildOutput = Get-Content -LiteralPath $BuildLog -Encoding UTF8
                $buildOutput | Select-Object -Last 6 | ForEach-Object { Write-Host $_ }
                $linkWarning = $buildOutput | Select-String -Pattern 'point to pages that are not on the site' | Select-Object -First 1
                if ($linkWarning) {
                    Write-Log ('构建提示：' + $linkWarning.Line.Trim()) 'WARN'
                }
            }
            Write-Log '本地构建通过'
        }
        else {
            Write-Log '已跳过本地构建预检（-SkipBuild）'
        }

        Invoke-GitStep '提交 content 变更' @('commit', '-m', 'Update digital garden', '--', 'content/')
        Invoke-GitStep '同步远端 v5（rebase）' @('pull', '--rebase', '--autostash', $Remote, $Branch)
        Invoke-GitStep '推送到 GitHub' @('push', $Remote, $Branch)
        Write-Log "发布完成。GitHub Actions 会自动构建并部署，稍后可访问：$SiteUrl"
    }
    else {
        throw "检查 content 暂存区失败（git 退出码 $diffCode）"
    }
}
catch {
    $exitCode = 1
    Write-Log ('发布失败：' + $_.Exception.Message) 'ERROR'
}
finally {
    if (-not $NoPause -and $Host.Name -eq 'ConsoleHost' -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected) {
        try {
            Write-Host "`n按任意键关闭..."
            [void][Console]::ReadKey($true)
        }
        catch { }
    }
}

exit $exitCode
