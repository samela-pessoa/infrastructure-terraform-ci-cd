#!/bin/sh
# Passos do Terraform usados por GitHub Actions, Azure DevOps e Jenkins.
# Uso: sh terraform.sh <validar-opcoes|lint|validate|testes|seguranca|plan|deploy|resumo>
set -eu

# Versão e SHA-256 fixos de cada binário (linux amd64).
TERRAFORM_VERSAO="1.10.2"
TERRAFORM_SHA256="c347b0223c12d315baf8c9cc69913d5dbeb4388e96abe17805be4da9b63b5cdd"
TRIVY_VERSAO="0.77.0"
TRIVY_SHA256="c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6"

# Contexto: o que a pipeline declara.
PRODUTO="${PRODUTO:-}"
COMPONENTE="${COMPONENTE:-}"
AMBIENTE="${AMBIENTE:-}"
BRANCH_DO_AMBIENTE="${BRANCH_DO_AMBIENTE:-main}"

# Opções da execução.
OPERACAO="${OPERACAO:-criar}"       # criar | destruir
CONFIRMACAO="${CONFIRMACAO:-}"      # na destruição, repete o nome do ambiente
GATES="${GATES:-}"                  # exceções, por exemplo: "lint=block testes=block"
VARIAVEIS="${VARIAVEIS:-}"          # JSON com variáveis que não ficam no tfvars
TOKEN_MODULOS="${TOKEN_MODULOS:-}"  # só para repositório de módulos privado
# O Azure DevOps entrega o próprio texto $(TOKEN_MODULOS) quando a variável não existe.
[ "$TOKEN_MODULOS" != '$(TOKEN_MODULOS)' ] || TOKEN_MODULOS=""

# Informado pela ferramenta de CI.
REF_ATUAL="${REF_ATUAL:-}"          # por exemplo: refs/heads/main
PULL_REQUEST="${PULL_REQUEST:-false}"
DIR_INFRA="${DIR_INFRA:-.}"
DIR_RESULTADOS="${DIR_RESULTADOS:-$PWD/resultados}"
DIR_FERRAMENTAS="${DIR_FERRAMENTAS:-$HOME/.cache/terraform-ci}"

# ---------- Mensagens e resultados ----------

aviso() {
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then echo "::warning::$1"
  elif [ -n "${TF_BUILD:-}" ]; then echo "##vso[task.logissue type=warning]$1"
  else echo "AVISO: $1"; fi
}

erro() {
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then echo "::error::$1"
  elif [ -n "${TF_BUILD:-}" ]; then echo "##vso[task.logissue type=error]$1"
  else echo "ERRO: $1"; fi
}

# Grava a linha do passo no relatório: estágio, verificação, resultado e detalhe.
registrar() { # registrar <resultado> <detalhe>
  mkdir -p "$DIR_RESULTADOS"
  printf '%s\t%s\t%s\t%s\n' "$estagio" "$verificacao" "$1" "$2" > "$DIR_RESULTADOS/$comando.tsv"
}

falhar() { # falhar <detalhe>
  registrar "Falha" "$1"
  erro "$verificacao: $1"
  exit 1
}

# Erro fora do previsto também deixa resultado.
ao_sair() {
  rc=$?
  if [ "$rc" -ne 0 ] && [ ! -f "$DIR_RESULTADOS/$comando.tsv" ]; then
    registrar "Falha" "o passo parou com código $rc"
  fi
}

# ---------- Regras ----------

na_branch_do_ambiente() {
  [ "$PULL_REQUEST" != "true" ] && [ "$REF_ATUAL" = "refs/heads/$BRANCH_DO_AMBIENTE" ]
}

# Modo de cada verificação: exceção declarada ou padrão do ambiente.
modo_do_gate() {
  for par in $GATES; do
    if [ "${par%%=*}" = "$1" ]; then echo "${par#*=}"; return; fi
  done
  if [ "$1" = "seguranca" ] && [ "$AMBIENTE" = "prod" ]; then echo "block"; else echo "report"; fi
}

# ---------- Ferramentas ----------

baixar() { # baixar <url> <sha256> <arquivo>
  curl -fsSL -o "$3" "$1"
  echo "$2  $3" | sha256sum -c - >/dev/null
}

usar_terraform() {
  destino="$DIR_FERRAMENTAS/terraform-$TERRAFORM_VERSAO"
  if [ ! -x "$destino/terraform" ]; then
    mkdir -p "$destino"
    tmp="$(mktemp -d)"
    baixar "https://releases.hashicorp.com/terraform/$TERRAFORM_VERSAO/terraform_${TERRAFORM_VERSAO}_linux_amd64.zip" "$TERRAFORM_SHA256" "$tmp/terraform.zip"
    unzip -oq "$tmp/terraform.zip" terraform -d "$tmp"
    mv "$tmp/terraform" "$destino/terraform"
    rm -rf "$tmp"
  fi
  PATH="$destino:$PATH"
  export PATH TF_IN_AUTOMATION=true TF_INPUT=false
}

usar_trivy() {
  destino="$DIR_FERRAMENTAS/trivy-$TRIVY_VERSAO"
  if [ ! -x "$destino/trivy" ]; then
    mkdir -p "$destino"
    tmp="$(mktemp -d)"
    baixar "https://github.com/aquasecurity/trivy/releases/download/v$TRIVY_VERSAO/trivy_${TRIVY_VERSAO}_Linux-64bit.tar.gz" "$TRIVY_SHA256" "$tmp/trivy.tgz"
    tar -xzf "$tmp/trivy.tgz" -C "$tmp" trivy
    mv "$tmp/trivy" "$destino/trivy"
    rm -rf "$tmp"
  fi
  PATH="$destino:$PATH"
  export PATH
}

entrar_no_ambiente() {
  cd "$DIR_INFRA/environments/$AMBIENTE"
}

# O token vai por variável de ambiente, só neste comando. Nada é gravado no agente.
terraform_init() {
  if [ -n "$TOKEN_MODULOS" ]; then
    GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0="url.https://x-access-token:${TOKEN_MODULOS}@github.com/.insteadOf" \
    GIT_CONFIG_VALUE_0="https://github.com/" \
      terraform init -lockfile=readonly "$@"
  else
    terraform init -lockfile=readonly "$@"
  fi
}

# ---------- Quality ----------

# Roda antes de tudo: opção errada falha aqui, sem baixar nada nem fazer login.
validar_opcoes() {
  [ -n "$PRODUTO" ] || falhar "informe produto"
  [ -n "$COMPONENTE" ] || falhar "informe componente"
  case "$AMBIENTE" in
    dev|test|prod) ;;
    *) falhar "ambiente deve ser dev, test ou prod" ;;
  esac
  for par in $GATES; do
    case "$par" in
      lint=block|lint=report|lint=skip) ;;
      testes=block|testes=report|testes=skip) ;;
      seguranca=block|seguranca=report|seguranca=skip) ;;
      *) falhar "gate inválido: $par" ;;
    esac
  done
  case "$OPERACAO" in
    criar) ;;
    destruir)
      [ "$CONFIRMACAO" = "$AMBIENTE" ] || falhar "para destruir, informe '$AMBIENTE' em confirmacao"
      na_branch_do_ambiente || falhar "a destruição só roda na branch $BRANCH_DO_AMBIENTE"
      ;;
    *) falhar "operacao deve ser criar ou destruir" ;;
  esac
  if ! na_branch_do_ambiente; then
    aviso "Plan e Deploy não rodam nesta execução. Esperado: refs/heads/$BRANCH_DO_AMBIENTE, fora de pull request. Atual: $REF_ATUAL"
  fi
  registrar "Sucesso" "$OPERACAO $PRODUTO-$COMPONENTE-$AMBIENTE"
}

lint() {
  modo="$(modo_do_gate lint)"
  if [ "$modo" = "skip" ]; then registrar "Ignorado" "desligado em gates"; return; fi
  usar_terraform; entrar_no_ambiente
  if terraform fmt -check -recursive -diff; then
    registrar "Sucesso" "terraform fmt"
  elif [ "$modo" = "block" ]; then
    falhar "rode terraform fmt"
  else
    registrar "Atenção" "rode terraform fmt"
    aviso "Lint: rode terraform fmt"
  fi
}

# Sem modo: configuração inválida sempre reprova.
validate() {
  usar_terraform; entrar_no_ambiente
  terraform_init -backend=false || falhar "terraform init falhou"
  terraform validate || falhar "terraform validate falhou"
  registrar "Sucesso" "terraform validate"
}

testes() {
  modo="$(modo_do_gate testes)"
  if [ "$modo" = "skip" ]; then registrar "Ignorado" "desligado em gates"; return; fi
  usar_terraform; entrar_no_ambiente
  # Sem arquivo de teste, o terraform test responde sucesso sem ter testado nada.
  if [ -z "$(find . -path ./.terraform -prune -o -name '*.tftest.hcl' -print -o -name '*.tftest.json' -print)" ]; then
    [ "$modo" = "block" ] && falhar "nenhum arquivo de teste encontrado"
    registrar "Não executado" "nenhum arquivo de teste encontrado"
    aviso "Testes: nenhum arquivo de teste encontrado"
    return
  fi
  terraform_init -backend=false || falhar "terraform init falhou"
  if terraform test; then
    registrar "Sucesso" "terraform test"
  elif [ "$modo" = "block" ]; then
    falhar "terraform test falhou"
  else
    registrar "Atenção" "terraform test falhou"
    aviso "Testes: terraform test falhou"
  fi
}

seguranca() {
  modo="$(modo_do_gate seguranca)"
  if [ "$modo" = "skip" ]; then registrar "Ignorado" "desligado em gates"; return; fi
  usar_terraform; usar_trivy; entrar_no_ambiente
  # Com os módulos baixados, o Trivy também avalia os recursos deles.
  terraform_init -backend=false || falhar "terraform init falhou"
  # O Trivy não lê os arquivos de variáveis sozinho. Sem eles, o for_each fica vazio e nada é avaliado.
  set --
  for arquivo in terraform.tfvars terraform.tfvars.json *.auto.tfvars *.auto.tfvars.json; do
    [ ! -f "$arquivo" ] || set -- "$@" --tf-vars "$arquivo"
  done
  mkdir -p "$DIR_RESULTADOS"
  log="$(mktemp)"
  rc=0
  trivy fs . --scanners misconfig,secret --severity HIGH,CRITICAL --exit-code 10 "$@" \
    --format table --output "$DIR_RESULTADOS/trivy.txt" 2> "$log" || rc=$?
  cat "$log" >&2
  # Variável sem valor pode esconder recurso: aparece no resultado.
  sem_valor="$(sed -n 's/.*Variable values were not found.*module="root" variables="\([^"]*\)".*/\1/p' "$log" | head -n 1)"
  rm -f "$log"
  ressalva=""
  [ -z "$sem_valor" ] || ressalva=" (sem valor para: $sem_valor)"
  [ ! -f "$DIR_RESULTADOS/trivy.txt" ] || cat "$DIR_RESULTADOS/trivy.txt"
  case "$rc" in
    0) registrar "Sucesso" "sem achados altos ou críticos$ressalva" ;;
    10)
      [ "$modo" = "block" ] && falhar "achados altos ou críticos em trivy.txt$ressalva"
      registrar "Bloqueio" "achados altos ou críticos em trivy.txt$ressalva"
      aviso "Segurança: há achados que reprovariam em produção"
      ;;
    *) falhar "a ferramenta falhou (código $rc): a verificação não foi feita" ;;
  esac
}

# ---------- Plan ----------

plan() {
  usar_terraform; entrar_no_ambiente
  [ -z "$VARIAVEIS" ] || printf '%s\n' "$VARIAVEIS" > pipeline.auto.tfvars.json
  terraform_init || falhar "terraform init falhou"
  set -- -lock-timeout=5m -out=tfplan
  [ "$OPERACAO" != "destruir" ] || set -- -destroy "$@"
  terraform plan "$@" || falhar "terraform plan falhou"
  mkdir -p "$DIR_RESULTADOS"
  terraform show -no-color tfplan > "$DIR_RESULTADOS/plan.txt" || falhar "terraform show falhou"
  if detalhe="$(grep '^Plan:' "$DIR_RESULTADOS/plan.txt")"; then :
  elif grep -q '^Changes to Outputs:' "$DIR_RESULTADOS/plan.txt"; then detalhe="só outputs mudam"
  else detalhe="sem alterações"; fi
  registrar "Sucesso" "$detalhe"
}

# ---------- Deploy ----------

# Aplica o plan aprovado. O próprio Terraform grava o state no backend.
deploy() {
  usar_terraform; entrar_no_ambiente
  [ -f tfplan ] || falhar "tfplan não encontrado"
  terraform_init || falhar "terraform init falhou"
  terraform apply -lock-timeout=5m tfplan || falhar "terraform apply falhou"
  if [ "$OPERACAO" = "destruir" ]; then
    restantes="$(terraform state list)" || falhar "não foi possível ler o state"
    if [ -n "$restantes" ]; then
      echo "$restantes"
      falhar "ainda há recursos no state"
    fi
    registrar "Sucesso" "ambiente destruído, state sem recursos"
  else
    registrar "Sucesso" "plan aplicado"
  fi
}

# ---------- Resumo ----------

# Uma linha por verificação. O que não deixou resultado aparece como não executado, com o motivo.
resumo() {
  # Em ordem inversa, a tentativa mais recente de um job vem primeiro.
  linhas="$(find "$DIR_RESULTADOS" -name '*.tsv' 2>/dev/null | sort -r | while IFS= read -r arq; do cat "$arq"; done)"
  if na_branch_do_ambiente; then motivo_entrega="um estágio anterior falhou ou a aprovação não foi dada"
  else motivo_entrega="só roda na branch $BRANCH_DO_AMBIENTE, fora de pull request"; fi
  echo "### $PRODUTO-$COMPONENTE-$AMBIENTE: $OPERACAO"
  echo
  echo "| Estágio | Verificação | Resultado | Detalhe |"
  echo "|---|---|---|---|"
  while IFS='|' read -r est ver; do
    linha="$(printf '%s\n' "$linhas" | awk -F '\t' -v e="$est" -v v="$ver" '$1 == e && $2 == v { print "| " $1 " | " $2 " | " $3 " | " $4 " |"; exit }')"
    if [ -z "$linha" ]; then
      if [ "$est" = "Quality" ]; then motivo="um passo anterior falhou"; else motivo="$motivo_entrega"; fi
      linha="| $est | $ver | Não executado | $motivo |"
    fi
    echo "$linha"
  done <<LISTA
Quality|Opções
Quality|Lint
Quality|Validate
Quality|Testes
Quality|Segurança
Plan|Plan
Deploy|Deploy
LISTA
}

executar() { # executar <estágio> <verificação> <função>
  estagio="$1"; verificacao="$2"
  rm -f "$DIR_RESULTADOS/$comando.tsv"
  trap ao_sair EXIT
  "$3"
}

comando="${1:-}"
case "$comando" in
  validar-opcoes) executar "Quality" "Opções" validar_opcoes ;;
  lint) executar "Quality" "Lint" lint ;;
  validate) executar "Quality" "Validate" validate ;;
  testes) executar "Quality" "Testes" testes ;;
  seguranca) executar "Quality" "Segurança" seguranca ;;
  plan) executar "Plan" "Plan" plan ;;
  deploy) executar "Deploy" "Deploy" deploy ;;
  resumo) resumo ;;
  *) erro "comando inválido: '$comando'"; exit 2 ;;
esac
