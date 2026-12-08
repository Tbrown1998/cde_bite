#!/usr/bin/env bash
check() { printf '%-24s' "$1"; shift; out=$("$@" 2>&1 | head -1) && echo "OK   $out" || echo "FAIL $out"; }
echo "== Memory"; free -h | awk '/Mem/ {print "WSL total memory:       " $2}'
echo "== Tools"
check git           git --version
check python        python3 --version
check uv            uv --version
check claude        claude --version
check docker        docker version --format 'client {{.Client.Version}} / server {{.Server.Version}}'
check docker-compose docker compose version
check terraform     terraform version
check aws           aws --version
check ssm-plugin    session-manager-plugin --version
check pre-commit    pre-commit --version
check tflint        tflint --version
check checkov       checkov --version
check hadolint      hadolint --version
check gitleaks      gitleaks version
echo "== Docker run"; docker run --rm hello-world | grep -m1 "Hello from Docker"
echo "== AWS identity"; aws sts get-caller-identity --query Arn --output text
echo "== GitHub SSH"; ssh -T git@github.com 2>&1 | head -1
echo "== Project folder"; pwd
