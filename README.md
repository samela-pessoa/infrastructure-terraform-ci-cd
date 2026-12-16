# infrastructure-terraform-ci-cd

Pipeline de Terraform para criar e destruir ambientes, com a mesma estrutura em GitHub Actions, Azure DevOps e Jenkins. O repositório de infraestrutura declara **o que é** em poucas linhas; este repositório decide **como** é verificado e aplicado.

Os exemplos usam o ambiente `dev` de [terraform-azure-infrastructure](https://github.com/samela-pessoa/terraform-azure-infrastructure). Os nomes são fictícios.

## Fluxo

![Quality roda em todo pull request e push. Plan, aprovação e Deploy rodam só na branch do ambiente. O Resumo reúne o resultado de todos](docs/fluxo.drawio.svg)

| Estágio | Faz | Roda quando |
|---|---|---|
| Quality | opções, lint, validate, testes e segurança | toda execução, inclusive pull request |
| Plan | gera o plan e o guarda | só na branch do ambiente |
| Deploy | aplica o plan guardado, depois da aprovação | depois do Plan |
| Resumo | uma linha por verificação, com o resultado e o motivo | sempre, exceto se a execução for cancelada |

A opção `operacao` define se o Plan é de criação ou de destruição. Os estágios são os mesmos.

## Estrutura

```text
docs/fluxo.drawio.svg            desenho acima, abre e edita no draw.io
scripts/terraform.sh             passos do Terraform, comuns às três ferramentas
.github/workflows/pipeline.yml   GitHub Actions: entrada única
azure-devops/
├── pipeline.yml                 Azure DevOps: entrada única
└── base/
    ├── stages/                  quality, plan, deploy e resumo
    ├── steps/                   passos compartilhados
    └── variables/               contexto entregue ao script
jenkins/vars/terraformPipeline.groovy   Jenkins: entrada única
exemplos/<ferramenta>/           pipelines prontas para copiar
├── exemplo-infra-dev            cria e atualiza, por push e pull request
└── exemplo-infra-destroy-dev    destrói, só manual
```

As ferramentas só organizam estágios, login e artefatos. A lógica do Terraform fica no script, então as três se comportam igual.

## Parâmetros

Os nomes são os mesmos nas três ferramentas.

| Parâmetro | Obrigatório | Padrão | Uso |
|---|---|---|---|
| `produto`, `componente` | sim | | nome da pipeline: `<produto>-<componente>-<ambiente>` |
| `ambiente` | sim | | `dev`, `test` ou `prod`; igual na pasta `environments/<ambiente>` e na aprovação |
| `branchDoAmbiente` | não | `main` | branch que libera Plan e Deploy |
| `operacao` | não | `criar` | `criar` ou `destruir` |
| `confirmacao` | na destruição | | precisa repetir o nome do ambiente |
| `gates` | não | | exceções de modo, por exemplo `lint=block testes=block` |
| `variaveis` | não | | JSON com variáveis do Terraform que não ficam no `tfvars` |
| `poolsPorJob` | não | agente hospedado (Jenkins: label `linux`) | agente de um job específico, por exemplo um na rede privada |
| `serviceConnection` | Azure DevOps | | service connection do Azure |

## Modos de verificação

| Verificação | dev e test | prod |
|---|---|---|
| `lint` (`terraform fmt`) e `testes` (`terraform test`) | report | report |
| `seguranca` (Trivy, severidade alta e crítica) | report | block |

`block` reprova a execução, `report` só avisa e `skip` não roda e registra que foi ignorado. `terraform validate` sempre reprova. O `terraform fmt` não confere arquivos `.tf.json`: em ambientes escritos em JSON, o lint cobre só os arquivos em HCL. Falha da própria ferramenta de segurança também reprova, em qualquer modo. Falso positivo vai no `.trivyignore` da pasta do ambiente, com justificativa.

O Trivy não lê os arquivos de variáveis sozinho: o script informa os `tfvars` do ambiente, para os recursos criados com `for_each` serem avaliados. Variável sem valor nesses arquivos aparece no detalhe do resultado.

## Destruição

- Só manual, em uma pipeline própria que usa a mesma entrada.
- A confirmação e a branch são conferidas no primeiro passo, antes de qualquer login.
- Passa pelo mesmo Plan e pela mesma aprovação do ambiente.
- O Terraform grava o state no backend ao terminar. Depois, a pipeline confere se o state ficou sem recursos e falha, listando o que sobrou.
- O arquivo de state, vazio, e a storage account do backend continuam existindo.

## Configuração

| Item | GitHub Actions | Azure DevOps | Jenkins |
|---|---|---|---|
| Este repositório | público, sem configuração | `resources.repositories` com o nome `templates` e uma service connection do GitHub | Global Pipeline Library `infrastructure-terraform-ci-cd`, com Library Path `jenkins` |
| Token de leitura do GitHub | opcional: secret `TOKEN_MODULOS` | opcional: variável secreta `TOKEN_MODULOS` | obrigatório: credential `github-modulos` (usuário e token) |
| Login no Azure | secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` e `AZURE_SUBSCRIPTION_ID`, com credencial federada | service connection com federação de identidade | credentials `azure-client-id`, `azure-client-secret`, `azure-tenant-id` e `azure-subscription-id` |
| Chave pública SSH | variable `SSH_PUBLIC_KEY` | variável `SSH_PUBLIC_KEY` | variável global `SSH_PUBLIC_KEY` |
| Aprovação | environment `dev` com revisores | environment `dev` com aprovação | `input` antes do Deploy |

> Configure a aprovação do environment antes da primeira execução. Sem essa regra, o Deploy segue sem pedir aprovação. No GitHub, revisores obrigatórios em repositório privado dependem do plano contratado.

**Token de leitura:** os repositórios são públicos, então o token só é necessário se você usar cópias privadas. No Jenkins, a credential é lida sempre e precisa existir.

**Credencial federada no GitHub Actions:** são duas, porque o Plan e o Deploy se identificam de formas diferentes. O Plan usa a branch (`ref:refs/heads/main`) e o Deploy usa o environment (`environment:dev`). Em repositórios criados depois de 15/07/2026, o subject também leva os IDs do dono e do repositório ([documentação](https://docs.github.com/en/actions/reference/security/oidc)).

**Prazo da aprovação no GitHub Actions:** o `tfplan` fica guardado por um dia. Depois disso, o Deploy falha e é preciso rodar a pipeline de novo.

**Aprovação recusada no Jenkins:** conta como execução cancelada, então não gera o Resumo.

O agente precisa de `git`, `curl`, `unzip` e `tar`. O script instala o Terraform e o Trivy em versão fixa, com o SHA-256 conferido.

## Decisões

- **Plan só na branch do ambiente.** Nenhuma credencial de cloud chega a um pull request. Em troca, o plan não aparece antes do merge.
- **O Deploy aplica o plan guardado.** O que foi aprovado é o que vai para o ambiente. O `tfplan` pode conter valor sensível e deve ser tratado como interno.
- **A pipeline é consumida pela branch `main`, sem tags.** A correção chega a todos na hora. Por isso, parâmetro novo precisa ter valor padrão e nada é removido sem migração. Com os módulos é o contrário: a versão é fixada por tag, porque uma mudança neles altera recursos.
- **Nenhum token em arquivo.** O acesso aos módulos vai por variável de ambiente, só no `terraform init`.

Para AWS ou GCP, o script é o mesmo. Muda o login do Plan e do Deploy.

## Status

**Testado localmente**

- O script, em `dash` e `busybox`: opções inválidas, os três modos, criação e destruição com state local, e sobra de recurso no state.
- `lint`, `validate` e `testes` nos ambientes `dev` de Azure, AWS e GCP, com os módulos baixados do GitHub, com e sem token.
- `seguranca` com o Trivy de verdade nos mesmos três ambientes em `report`, e no de Azure também em `block` e `skip`.
- As três pipelines em um simulador, com os passos executados de verdade: pull request, criação, aprovação recusada (GitHub Actions e Jenkins), destruição recusada e destruição completa.
- Os arquivos do GitHub Actions e a pipeline expandida do Azure DevOps contra os schemas oficiais.

**Testado no GitHub Actions**

- O script (`lint`, `validate` e `testes`), pelo workflow `validar` dos repositórios de ambiente de Azure, AWS e GCP, sem token.

**Ainda não testado**

- A pipeline completa (`pipeline.yml`, com Plan, aprovação e Deploy) no GitHub Actions, e a execução no Azure DevOps e no Jenkins.
- Login no Azure, backend `azurerm`, `plan` e `apply` na cloud.
