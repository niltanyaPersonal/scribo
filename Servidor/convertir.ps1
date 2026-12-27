# Convierte un Word o PowerPoint en PDF con el Office de este PC. Recibe una copia temporal: el original no se abre.
param([string]$Entrada, [string]$Salida, [string]$Tipo)
$ErrorActionPreference = 'Stop'
$nombre = if ($Tipo -eq 'word') { 'WINWORD' } else { 'POWERPNT' }
$antes = @(Get-Process $nombre -ErrorAction SilentlyContinue | ForEach-Object Id)
$app = if ($Tipo -eq 'word') { New-Object -ComObject Word.Application } else { New-Object -ComObject PowerPoint.Application }
# Solo cuenta como propio el proceso que Office abre para automatizar, nunca el que tenga abierto el usuario.
$propio = Get-CimInstance Win32_Process -Filter "Name='$nombre.EXE'" | Where-Object { $antes -notcontains $_.ProcessId -and $_.CommandLine -match 'Automation|Embedding' } | Select-Object -First 1
if ($propio) { [Console]::Out.WriteLine($propio.ProcessId); [Console]::Out.Flush() }
$doc = $null
try {
  $app.AutomationSecurity = 3   # sin macros
  if ($Tipo -eq 'word') {
    $app.DisplayAlerts = 0
    $doc = $app.Documents.Open($Entrada, $false, $true, $false, 'x')
    $doc.ExportAsFixedFormat($Salida, 17)
  } else {
    $app.DisplayAlerts = 1
    $doc = $app.Presentations.Open($Entrada, -1, 0, 0)
    $doc.SaveAs($Salida, 32)
  }
} finally {
  if ($doc) { if ($Tipo -eq 'word') { $doc.Close(0) } else { $doc.Close() } }
  if ($propio) { $app.Quit() }
}
