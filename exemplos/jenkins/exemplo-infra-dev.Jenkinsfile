// Cria e atualiza o ambiente dev. Troque "exemplo" pelo nome do seu produto.
// Copiar para o repositório de infraestrutura. Job multibranch: exemplo-infra-dev.
@Library('infrastructure-terraform-ci-cd@main') _

terraformPipeline(
    produto: 'exemplo',
    componente: 'infra',
    ambiente: 'dev',
    branchDoAmbiente: 'main',
    operacao: 'criar',
    gates: 'lint=block testes=block', // exceção: neste repositório, lint e testes reprovam
    variaveis: """{"ssh_public_key": "${env.SSH_PUBLIC_KEY}"}"""
)
