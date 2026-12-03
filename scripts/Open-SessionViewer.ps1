[CmdletBinding()]
param(
    [string]$ArtifactsPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'artifacts\sessions'),
    [switch]$Open
)

$ErrorActionPreference = 'Stop'
$resolvedRoot = [IO.Path]::GetFullPath($ArtifactsPath)
if (-not (Test-Path -LiteralPath $resolvedRoot -PathType Container)) {
    New-Item -ItemType Directory -Force -Path $resolvedRoot | Out-Null
}
$indexPath = Join-Path $resolvedRoot 'index.html'

$sessions = @()
foreach ($sessionDir in (Get-ChildItem -LiteralPath $resolvedRoot -Directory | Sort-Object LastWriteTime -Descending)) {
    $resultFile = Join-Path $sessionDir.FullName 'output\result.json'
    if (-not (Test-Path -LiteralPath $resultFile -PathType Leaf)) { continue }
    try {
        $result = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json
        $outputDir = Join-Path $sessionDir.FullName 'output'
        $artifacts = @()
        foreach ($file in (Get-ChildItem -LiteralPath $outputDir -File -Recurse | Sort-Object FullName)) {
            $relative = $file.FullName.Substring($sessionDir.FullName.Length).TrimStart('\','/')
            $relativeUrl = (($relative -split '[\\/]') | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
            $kind = if ($file.Extension -eq '.png') { 'image' } elseif ($file.Extension -in @('.json','.txt','.log')) { 'document' } else { 'file' }
            $artifacts += [ordered]@{
                name = $file.Name
                path = $relativeUrl
                kind = $kind
                bytes = $file.Length
                modified = $file.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
            }
        }
        $scenarioSteps = @()
        $scenarioFile = Join-Path $outputDir 'ui-scenario-results.json'
        if (Test-Path -LiteralPath $scenarioFile -PathType Leaf) {
            try {
                $scenarioData = Get-Content -LiteralPath $scenarioFile -Raw | ConvertFrom-Json
                $scenarioSteps = @($scenarioData.Steps | ForEach-Object {
                    [ordered]@{
                        step = $_.Step
                        action = [string]$_.Action
                        target = [string]$_.Target
                        status = [string]$_.Status
                        durationMs = $_.DurationMs
                        error = [string]$_.Error
                    }
                })
            } catch {
                Write-Warning "Could not read UI scenario details '$scenarioFile': $($_.Exception.Message)"
            }
        }
        $sessions += [ordered]@{
            id = [string]$result.SessionId
            app = [string]$result.AppFileName
            status = [string]$result.Status
            exitCode = $result.ExitCode
            started = [string]$result.StartedAtUtc
            finished = [string]$result.FinishedAtUtc
            guest = [string]$result.GuestComputerName
            uiStatus = [string]$result.UiScenarioStatus
            uiPassed = $result.UiScenarioPassed
            uiFailed = $result.UiScenarioFailed
            crashCount = $result.ApplicationEventCount
            folder = [Uri]::EscapeDataString($sessionDir.Name)
            scenarioSteps = @($scenarioSteps)
            artifacts = @($artifacts)
        }
    } catch {
        Write-Warning "Skipping unreadable session result '$resultFile': $($_.Exception.Message)"
    }
}

$json = if ($sessions.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject @($sessions) -Depth 8 -Compress }
$json = $json.Replace('<','\u003c').Replace('>','\u003e').Replace('&','\u0026')
$template = @'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Emulator Windows — Session Viewer</title>
<style>
:root{color-scheme:dark;--bg:#10151d;--panel:#192230;--line:#2b394b;--muted:#a7b4c5;--text:#edf3fa;--accent:#79b8ff}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px/1.5 system-ui,Segoe UI,sans-serif}
header{padding:24px max(20px,calc((100vw - 1180px)/2));background:#151e2a;border-bottom:1px solid var(--line)}
h1{font-size:25px;margin:0 0 4px}.sub{color:var(--muted)}main{max-width:1180px;margin:24px auto;padding:0 18px}
.toolbar{display:flex;gap:12px;align-items:center;justify-content:space-between;margin-bottom:18px;flex-wrap:wrap}
input,select,button{background:#202d3d;color:var(--text);border:1px solid var(--line);border-radius:8px;padding:9px 12px;font:inherit}
input{min-width:230px}button{cursor:pointer}button:hover,a:hover{filter:brightness(1.2)}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,480px),1fr));gap:16px}
.card{background:var(--panel);border:1px solid var(--line);border-radius:12px;padding:16px;min-width:0}
.card h2{font-size:18px;margin:0 0 8px;overflow-wrap:anywhere}.meta{color:var(--muted);font-size:13px}
.pill{display:inline-block;padding:3px 9px;border-radius:999px;background:#34465b;font-size:12px;margin-left:8px}
.passed{background:#174b38}.failed,.error,.timeout,.ui-test-failed,.nonzero-exit{background:#633039}
.stats{display:flex;gap:14px;flex-wrap:wrap;margin:12px 0;color:var(--muted);font-size:13px}
details{border-top:1px solid var(--line);margin-top:12px;padding-top:10px}summary{cursor:pointer;font-weight:600}
ul{padding-left:20px;margin:10px 0}li{margin:6px 0;overflow-wrap:anywhere}a{color:var(--accent);text-decoration:none}
.preview{display:block;max-width:100%;max-height:260px;object-fit:contain;background:#0c1118;border-radius:8px;margin:8px 0}
.empty{padding:32px;text-align:center;color:var(--muted);border:1px dashed var(--line);border-radius:12px}
footer{color:var(--muted);font-size:12px;margin:22px 0}
</style>
</head>
<body>
<header><h1>Emulator Windows — Session Viewer</h1><div class="sub">Local test evidence, screenshots, logs, UI snapshots, and application events</div></header>
<main>
<div class="toolbar"><div><strong id="count">0 sessions</strong><div class="meta">Re-run the viewer command after a session finishes to rebuild this report.</div></div><div><input id="search" type="search" placeholder="Filter by app, session, status…"></div></div>
<div id="sessions" class="grid"></div><footer>Viewer data is generated locally from session output folders. No data is uploaded.</footer>
</main>
<script id="session-data" type="application/json">__SESSION_DATA__</script>
<script>
const root=document.getElementById('sessions');
const data=JSON.parse(document.getElementById('session-data').textContent);
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const size=n=>n<1024?n+' B':n<1048576?(n/1024).toFixed(1)+' KB':(n/1048576).toFixed(1)+' MB';
function render(){
 const q=document.getElementById('search').value.toLowerCase();
 const rows=data.filter(s=>[s.id,s.app,s.status,s.uiStatus].join(' ').toLowerCase().includes(q));
 document.getElementById('count').textContent=rows.length+' of '+data.length+' sessions';
 root.replaceChildren();
 if(!rows.length){const e=document.createElement('div');e.className='empty';e.textContent='No matching sessions. Run an app session, then regenerate the viewer report.';root.append(e);return}
 for(const s of rows){
  const card=document.createElement('article');card.className='card';
  const status=esc(s.status||'unknown');
  const files=s.artifacts.map(a=>'<li><a href="./'+esc(s.folder)+'/'+esc(a.path)+'" target="_blank" rel="noopener">'+esc(a.name)+'</a> <span class="meta">('+size(a.bytes)+')</span>'+(a.kind==='image'?'<a href="./'+esc(s.folder)+'/'+esc(a.path)+'" target="_blank" rel="noopener"><img class="preview" loading="lazy" src="./'+esc(s.folder)+'/'+esc(a.path)+'" alt="'+esc(a.name)+'"></a>':'')+'</li>').join('');
  card.innerHTML='<h2>'+esc(s.app||'Unknown application')+' <span class="pill '+status+'">'+status+'</span></h2>'+
   '<div class="meta">Session '+esc(s.id)+' · '+esc(s.started)+'</div>'+
   '<div class="stats"><span>Exit: '+esc(s.exitCode)+'</span><span>UI: '+esc(s.uiStatus||'not-run')+'</span><span>Assertions: '+esc(s.uiPassed||0)+' passed / '+esc(s.uiFailed||0)+' failed</span><span>App events: '+esc(s.crashCount||0)+'</span></div>'+
   (s.scenarioSteps&&s.scenarioSteps.length?'<details><summary>UI scenario steps ('+s.scenarioSteps.length+')</summary><ul>'+s.scenarioSteps.map(x=>'<li><strong>'+esc(x.step)+'. '+esc(x.action)+'</strong> — '+esc(x.status)+' · '+esc(x.durationMs)+' ms'+(x.target?' · '+esc(x.target):'')+(x.error?'<div class="meta">'+esc(x.error)+'</div>':'')+'</li>').join('')+'</ul></details>':'')+
   '<details><summary>Artifacts ('+s.artifacts.length+')</summary>'+(files?'<ul>'+files+'</ul>':'<p class="meta">No output files found.</p>')+'</details>';
  root.append(card);
 }
}
document.getElementById('search').addEventListener('input',render);
render();
</script>
</body>
</html>
'@
$html = $template.Replace('__SESSION_DATA__', $json)
Set-Content -LiteralPath $indexPath -Value $html -Encoding UTF8
Write-Host "Session viewer generated: $indexPath" -ForegroundColor Cyan
Write-Host "Sessions indexed: $($sessions.Count)"
if ($Open) { Start-Process -FilePath $indexPath }
$indexPath
