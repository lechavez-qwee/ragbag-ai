param(
    [switch]$Destroy,
    [string]$Region = "us-east-1"
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$InfraDir = $PSScriptRoot
$EnvFile = Join-Path $InfraDir ".env.prod"

function Assert-AwsCli {
    $aws = Get-Command aws -ErrorAction SilentlyContinue
    if (-not $aws) {
        $candidates = @(
            "$env:ProgramFiles\Amazon\AWSCLIV2\aws.exe",
            "${env:ProgramFiles(x86)}\Amazon\AWSCLIV2\aws.exe"
        )
        foreach ($path in $candidates) {
            if (Test-Path $path) {
                $dir = Split-Path $path
                $env:Path = "$dir;$env:Path"
                return
            }
        }
        throw "AWS CLI is not installed or not on PATH. Open a new terminal after install, then re-run."
    }
}

function Assert-AwsIdentity {
    Write-Host "Checking AWS credentials..."
    aws sts get-caller-identity --region $Region | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw @"
AWS is not logged in.

Create an IAM access key (console):
  1. https://console.aws.amazon.com/iam/home#/security_credentials
     or IAM -> Users -> your user -> Security credentials -> Create access key
  2. Choose "Command Line Interface (CLI)"
  3. Then run:

     aws configure

     Access key ID:     (paste)
     Secret access key: (paste)
     Default region:    $Region
     Default output:    json
"@
    }
}

Assert-AwsCli
Assert-AwsIdentity

Push-Location $InfraDir
try {
    terraform init -input=false
    if ($Destroy) {
        terraform destroy -auto-approve -var "aws_region=$Region"
        return
    }

    if (-not (Test-Path $EnvFile)) {
        Copy-Item (Join-Path $InfraDir "env.prod.example") $EnvFile
        throw @"
Created infra/aws/.env.prod from the example.

Edit that file before deploying:
  - LLM_API_KEY
  - POSTGRES_PASSWORD
  - AUTH_JWT_SECRET
  - AUTH_USERS passwords

Then re-run:  powershell -File infra/aws/deploy.ps1
"@
    }

    $envText = Get-Content $EnvFile -Raw
    if ($envText -match "sk-replace-me" -or $envText -match "replace-with-a-long-random") {
        throw "infra/aws/.env.prod still has placeholder secrets. Fill LLM_API_KEY, POSTGRES_PASSWORD, AUTH_JWT_SECRET, and AUTH_USERS, then re-run."
    }

    terraform apply -auto-approve -var "aws_region=$Region"
    $ip = terraform output -raw public_ip
    $keyPath = terraform output -raw key_path
    $dashboard = terraform output -raw dashboard_url
    $apiDocs = terraform output -raw api_docs_url

    Write-Host "Waiting for SSH on $ip ..."
    $sshReady = $false
    for ($i = 0; $i -lt 36; $i++) {
        $psi = Start-Process -FilePath "ssh" -ArgumentList @(
            "-i", $keyPath,
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=5",
            "ec2-user@$ip",
            "test -d /opt/ai-rag-bi && docker compose version"
        ) -Wait -PassThru -NoNewWindow
        if ($psi.ExitCode -eq 0) {
            $sshReady = $true
            break
        }
        Start-Sleep -Seconds 10
    }
    if (-not $sshReady) {
        throw "Timed out waiting for SSH/Docker on $ip. The instance may still be installing Docker; wait a minute and re-run deploy.ps1."
    }

    $remote = "ec2-user@${ip}:/opt/ai-rag-bi/"
    $scpArgs = @(
        "-i", $keyPath,
        "-o", "StrictHostKeyChecking=accept-new",
        "-r",
        (Join-Path $RepoRoot "apps"),
        (Join-Path $RepoRoot "libs"),
        (Join-Path $RepoRoot "alembic"),
        (Join-Path $RepoRoot "alembic.ini"),
        (Join-Path $RepoRoot "pyproject.toml"),
        (Join-Path $RepoRoot "README.md"),
        (Join-Path $RepoRoot "Dockerfile"),
        (Join-Path $RepoRoot "Dockerfile.web"),
        (Join-Path $RepoRoot "docker-compose.prod.yml"),
        $remote
    )
    scp @scpArgs
    if ($LASTEXITCODE -ne 0) { throw "scp of application files failed." }

    scp -i $keyPath -o StrictHostKeyChecking=accept-new $EnvFile "ec2-user@${ip}:/opt/ai-rag-bi/.env"
    if ($LASTEXITCODE -ne 0) { throw "scp of .env failed." }

    scp -i $keyPath -o StrictHostKeyChecking=accept-new (Join-Path $InfraDir "bootstrap-remote.sh") "ec2-user@${ip}:/opt/ai-rag-bi/bootstrap-remote.sh"
    if ($LASTEXITCODE -ne 0) { throw "scp of bootstrap script failed." }

    ssh -i $keyPath -o StrictHostKeyChecking=accept-new "ec2-user@$ip" "chmod +x /opt/ai-rag-bi/bootstrap-remote.sh && /opt/ai-rag-bi/bootstrap-remote.sh"
    if ($LASTEXITCODE -ne 0) { throw "Remote docker compose failed. SSH in and check: sudo docker compose logs" }

    Write-Host ""
    Write-Host "Dashboard: $dashboard"
    Write-Host "API docs:  $apiDocs"
    Write-Host "SSH:       ssh -i `"$keyPath`" ec2-user@$ip"
    Write-Host ""
    Write-Host "This is HTTP on a public IP (portfolio demo). Tear down with:"
    Write-Host "  powershell -File infra/aws/deploy.ps1 -Destroy"
}
finally {
    Pop-Location
}
