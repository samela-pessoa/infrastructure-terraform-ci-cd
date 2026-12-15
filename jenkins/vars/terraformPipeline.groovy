// Entrada única: monta os estágios Quality, Plan, Deploy e Resumo.

def call(Map config) {
    def obrigatorias = ['produto', 'componente', 'ambiente']
    def padrao = [branchDoAmbiente: 'main', operacao: 'criar', confirmacao: '', gates: '', variaveis: '', poolsPorJob: [:]]

    // Opção com nome errado falha aqui, antes de qualquer estágio.
    def faltando = obrigatorias.findAll { !config[it] }
    def desconhecidas = config.keySet().findAll { !(it in obrigatorias) && !padrao.containsKey(it) }
    if (faltando) { error "Informe: ${faltando.join(', ')}" }
    if (desconhecidas) { error "Opção desconhecida: ${desconhecidas.join(', ')}" }

    def opcoes = padrao + config
    def pools = [quality: 'linux', seguranca: 'linux', plan: 'linux', deploy: 'linux', resumo: 'linux'] + opcoes.poolsPorJob
    def naBranchDoAmbiente = !env.CHANGE_ID && env.BRANCH_NAME == opcoes.branchDoAmbiente
    def arquivoPlan = "infra/environments/${opcoes.ambiente}/tfplan"

    pipeline {
        agent none

        options {
            disableConcurrentBuilds()
            skipDefaultCheckout()
            timestamps()
        }

        environment {
            PRODUTO = "${opcoes.produto}"
            COMPONENTE = "${opcoes.componente}"
            AMBIENTE = "${opcoes.ambiente}"
            BRANCH_DO_AMBIENTE = "${opcoes.branchDoAmbiente}"
            OPERACAO = "${opcoes.operacao}"
            CONFIRMACAO = "${opcoes.confirmacao}"
            GATES = "${opcoes.gates}"
            REF_ATUAL = "refs/heads/${env.BRANCH_NAME}"
            PULL_REQUEST = "${env.CHANGE_ID ? 'true' : 'false'}"
        }

        stages {
            stage('Quality') {
                parallel {
                    stage('Verificações') {
                        agent { label "${pools.quality}" }
                        steps {
                            script {
                                rodarJob('quality') {
                                    executar('validar-opcoes')
                                    executar('lint')
                                    executar('validate')
                                    executar('testes')
                                }
                            }
                        }
                    }
                    stage('Segurança') {
                        agent { label "${pools.seguranca}" }
                        steps {
                            script {
                                rodarJob('seguranca') {
                                    executar('seguranca')
                                }
                            }
                        }
                    }
                }
            }

            stage('Plan') {
                when {
                    beforeAgent true
                    expression { naBranchDoAmbiente }
                }
                agent { label "${pools.plan}" }
                steps {
                    script {
                        rodarJob('plan') {
                            executarComLogin('plan', opcoes.variaveis)
                            // O tfplan pode conter valor sensível: sai do agente no fim do job e fica só no stash desta execução.
                            stash name: 'tfplan', includes: arquivoPlan
                        }
                    }
                }
            }

            stage('Deploy') {
                when {
                    beforeInput true
                    beforeAgent true
                    expression { naBranchDoAmbiente }
                }
                // A aprovação vem antes do agente, para não ocupar um executor enquanto espera.
                input {
                    message 'Aplicar o plan desta execução?'
                    ok 'Aplicar'
                }
                agent { label "${pools.deploy}" }
                steps {
                    script {
                        rodarJob('deploy') {
                            unstash 'tfplan'
                            executarComLogin('deploy', '')
                        }
                    }
                }
            }
        }

        post {
            always {
                script {
                    if (currentBuild.currentResult != 'ABORTED') { resumo(pools.resumo) }
                }
            }
        }
    }
}

// Baixa os repositórios, roda os passos e guarda os resultados, mesmo quando um passo falha.
// No fim, limpa a pasta: o tfplan e as variáveis não ficam no agente.
def rodarJob(String job, Closure passos) {
    baixarRepositorios()
    try {
        passos()
    } finally {
        stash name: "resultados-${job}", includes: 'resultados/**', allowEmpty: true
        archiveArtifacts artifacts: 'resultados/*.txt', allowEmptyArchive: true
        deleteDir()
    }
}

// Baixa este repositório em templates/ e o de infraestrutura em infra/.
def baixarRepositorios() {
    deleteDir()
    dir('templates') {
        git url: 'https://github.com/samela-pessoa/infrastructure-terraform-ci-cd.git', branch: 'main', credentialsId: 'github-modulos'
    }
    dir('infra') { checkout scm }
}

def executar(String comando) {
    withCredentials([usernamePassword(credentialsId: 'github-modulos', usernameVariable: 'USUARIO_MODULOS', passwordVariable: 'TOKEN_MODULOS')]) {
        withEnv(["DIR_INFRA=${env.WORKSPACE}/infra", "DIR_RESULTADOS=${env.WORKSPACE}/resultados"]) {
            sh "sh templates/scripts/terraform.sh ${comando}"
        }
    }
}

// Login no Azure com client secret guardado no Jenkins.
def executarComLogin(String comando, String variaveis) {
    withCredentials([
        string(credentialsId: 'azure-client-id', variable: 'ARM_CLIENT_ID'),
        string(credentialsId: 'azure-client-secret', variable: 'ARM_CLIENT_SECRET'),
        string(credentialsId: 'azure-tenant-id', variable: 'ARM_TENANT_ID'),
        string(credentialsId: 'azure-subscription-id', variable: 'ARM_SUBSCRIPTION_ID')
    ]) {
        withEnv(["VARIAVEIS=${variaveis}"]) { executar(comando) }
    }
}

// Erro no relatório não derruba a entrega.
def resumo(String pool) {
    try {
        node(pool) {
            baixarRepositorios()
            for (job in ['quality', 'seguranca', 'plan', 'deploy']) {
                try { unstash "resultados-${job}" } catch (ignorado) { echo "Sem resultados de ${job}." }
            }
            executar('resumo')
        }
    } catch (falha) {
        echo "AVISO: o resumo não foi gerado: ${falha.message}"
    }
}
