
$query = [Console]::In.ReadToEnd() | ConvertFrom-Json

$containerName = "floci-aws-valkey-$($query.cluster_id)"

$found = docker ps `
  --filter ("name=^/" + $containerName + '$') `
  --format '{{.Names}}'

if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($found)) {
    throw "Redis container was not found: $containerName"
}

@{
    address = $found.Trim()
} | ConvertTo-Json -Compress
