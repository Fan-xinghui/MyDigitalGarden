#Requires -Version 5.1
<#
.SYNOPSIS
    把 Quartz content 目录中已经准备好的公开笔记发布到 GitHub Pages。

.DESCRIPTION
    流程：检查分支 -> 暂存 content -> 本地构建预检 -> 提交 -> 与远端 v5 变基同步 -> 推送。
    笔记（以及引用的图片等附件）需要先手动复制到 content 目录；本脚本不再从
    Obsidian 库同步目录。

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
    & git @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Title 失败（git 退出码 $LASTEXITCODE）"
    }
}

$exitCode = 0

try {
    Write-Log '开始发布数字花园网站'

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

    Invoke-GitStep '暂存 content 目录中的变更' @('add', '-A', '--', 'content/')

    git diff --cached --quiet -- content/
    $diffCode = $LASTEXITCODE
    if ($diffCode -eq 0) {
        Write-Log 'content 没有变化，无需发布'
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
