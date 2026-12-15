// Destrói o ambiente dev. Troque "exemplo" pelo nome do seu produto.
// Copiar para o repositório de infraestrutura. Job multibranch: exemplo-infra-destroy-dev.
// Só manual: no job, marque "Suppress automatic SCM triggering". Execução automática seria recusada, por falta da confirmação.
@Library('infrastructure-terraform-ci-cd@main') _

properties([
    overrideIndexTriggers(false),
    parameters([
        string(name: 'CONFIRMACAO', defaultValue: '', description: 'Para destruir, digite o nome do ambiente (dev)')
    ])
])

terraformPipeline(
    produto: 'exemplo',
    componente: 'infra',
    ambiente: 'dev',
    branchDoAmbiente: 'main',
    operacao: 'destruir',
    confirmacao: params.CONFIRMACAO ?: '',
    gates: 'lint=block testes=block', // exceção: neste repositório, lint e testes reprovam
    variaveis: """{"ssh_public_key": "${env.SSH_PUBLIC_KEY}"}"""
)
