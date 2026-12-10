# CITSmart Watch

Monitor de chamados do CITSmart na barra de menus. Consulta as solicitações do
usuário logado em intervalos regulares e avisa quando algo muda.

A implementação atual é macOS (Swift, AppKit). Este documento descreve o fluxo e
a estrutura de forma independente de plataforma, para servir de base ao porte
Windows e Linux.

## Como executar

```
swift test
./scripts/run-macos.sh
```

`run-macos.sh` compila, encerra a instância anterior e abre o app.
Com `--icon-cache` ele também reinicia o Finder para atualizar o ícone do bundle.

Para compilar sem abrir:

```
./scripts/build-macos.sh
```

## Estrutura

```
Sources/
  CITSmartCore/        portável: nenhuma dependência de interface
    Core.swift         Ticket, Change, Snapshot, MonitorError, Diff, Settings, Store
    Auth.swift         OIDCConfig, TokenSet, SessionUser, PKCE, AuthClient
    Portal.swift       RequestStatus, JSONParser, PortalClient
  CITSmartMac/         específico de macOS
    WatchApp.swift     controlador, menu da barra, notificações, ciclo
    Login.swift        janela de login (WKWebView) que captura o código OAuth
    Setup.swift        janela de configuração do servidor
Resources/icon/        PNG 16 a 1024, icns, ico, svg, svg monocromático
scripts/               build-macos.sh, run-macos.sh
Tests/                 testes do core
```

A separação importa para o porte: tudo em `CITSmartCore` depende apenas de
Foundation, HTTP e JSON. O que precisa ser reescrito por plataforma é a interface,
o armazenamento da credencial, as notificações e a janela de login.

## Fluxo

```
                 primeira execução
                        |
                        v
            +---------------------------+
            | Configurar servidor       |  nome, portal, SSO, client_id,
            | (Setup)                   |  redirect_uri, tela de solicitações
            +---------------------------+
                        |
                        v
            +---------------------------+
            | Login OIDC                |  navegador embutido
            +---------------------------+
                        |
         code + PKCE    v
            +---------------------------+
            | Troca por tokens          |  access 300s, refresh 1800s
            +---------------------------+
                        |
                        v
            +---------------------------+
            | Abre sessão de cookie     |  POST /_api/set-cookie
            +---------------------------+
                        |
                        v
            +---------------------------+
            | Identifica o usuário      |  getUserLogged -> idUsuario
            +---------------------------+
                        |
                        v
   +------------------------------------------------+
   | Ciclo, a cada 15 min (teto de 25)              |
   |  1. renova token se vencido                    |
   |  2. reabre a sessão de cookie                  |
   |  3. lista solicitações do usuário              |
   |  4. compara com o retrato anterior             |
   |  5. notifica, grava o retrato, atualiza o menu |
   +------------------------------------------------+
```

### Autenticação

Keycloak, cliente público, `authorization_code` com PKCE S256. Não há token de API
de autoatendimento no portal, e o fluxo abaixo foi levantado a partir do tráfego
real do front-end.

1. Abre `{issuer}/protocol/openid-connect/auth` com `client_id`, `redirect_uri`,
   `state`, `nonce`, `response_type=code`, `response_mode=fragment`, `scope=openid`,
   `code_challenge` e `code_challenge_method=S256`.
2. O `redirect_uri` registrado é uma URL https do próprio portal, não um esquema
   próprio do aplicativo. Por isso o retorno é capturado interceptando a navegação
   do navegador embutido até `{redirect_uri}#code=...&state=...`. O `state` é
   conferido antes de aceitar o código.
3. `POST {issuer}/protocol/openid-connect/token` com `grant_type=authorization_code`,
   `code`, `client_id`, `redirect_uri` e `code_verifier`.
   Resposta: `access_token` (300s), `refresh_token` (1800s), `token_type=Bearer`.
4. As rotas de dados não aceitam bearer. É preciso trocar o token por sessão:
   `POST {portal}/_api/set-cookie`, corpo `application/x-www-form-urlencoded`
   com `HYPER-AUTH-TOKEN={access_token}`. O cookie devolvido autentica as chamadas
   seguintes.
5. Renovação: `grant_type=refresh_token`. Como o refresh vale 1800s, o intervalo do
   ciclo é limitado a 25 minutos. Cada ciclo renova, então não existe timer separado
   para a sessão.

### Endpoints usados

Todos são `POST` com corpo JSON e respondem JSON.

| Rota | Para que serve |
|---|---|
| `/_api/set-cookie` | troca o access_token por sessão de cookie |
| `/citsmart/rest/citajax/experienceCenter/getUserLogged` | identifica o usuário logado |
| `/citsmart/rest/citajax/experienceCenterRequests/listMyRequests` | lista as solicitações |
| `/citsmart/rest/citajax/experienceCenterRequests/getStatusFilter` | situações disponíveis |

`getUserLogged` recebe `{"realUrl":"/citsmart/experienceCenter/experienceCenter.load"}`
e devolve `idUsuario`, `login` e `nomeUsuario`. O `idUsuario` é o `idSolicitante`
da listagem.

`listMyRequests` recebe:

```json
{
  "object": {
    "paginaSelecionada": 1,
    "idSolicitacao": null,
    "idSolicitante": 30071,
    "idStatus": null,
    "ordenarPor": "dataHoraLimiteCriacao",
    "direcaoOrdem": "DESC",
    "tamanhoDescricaoNaListagem": 50,
    "descricaoNaoFormatada": true
  },
  "realUrl": "/citsmart/experienceCenterRequests/experienceCenterRequests.load"
}
```

e devolve `requests`, `lastPage` e `totalRequests`. A consulta sempre usa
`idStatus: null`: o filtro de situações é aplicado localmente, para não perder a
transição de um chamado que sai da faixa monitorada.

### Campos aproveitados

Cada registro de `requests` traz cerca de 400 propriedades, a maioria nula.
Os campos usados são:

| Campo | Uso |
|---|---|
| `id` | identificador do chamado |
| `idStatus` | situação, traduzida localmente |
| `servico` ou `serviceName` | título exibido |
| `tarefa` | etapa atual |
| `dataHoraSolicitacaoStr` | data de abertura |
| `dtLastModification` | assinatura de mudança |
| `requestTrackingCount` | assinatura de mudança |
| `qtdeMensagens` | assinatura de mudança |
| `qtdeAnexos` | assinatura de mudança |
| `linkSolicitacaoServico` | âncora HTML de onde sai a URL de detalhe |

Situações, conforme `getStatusFilter`:

| id | rótulo |
|---|---|
| 1 | Em andamento |
| 2 | Suspensa |
| 3 | Cancelada |
| 4 | Resolvida |
| 5 | Reaberta |
| 6 | Fechada |

O campo `situacao` vem como chave de internacionalização, por exemplo
`citcorpore.comum.fechada`, por isso o rótulo sai do `idStatus`.

### Detecção de mudanças

O estado é um retrato com os chamados e uma assinatura por chamado, gravado em
disco entre execuções. A cada ciclo o retrato novo é comparado com o anterior:

- chamado presente agora e ausente antes -> `created`
- `status` diferente -> `status`
- assinatura diferente -> `occurrence`

A assinatura é `dtLastModification|requestTrackingCount|qtdeMensagens|qtdeAnexos`,
montada a partir da própria listagem. A rota de ocorrências do portal existe, mas
devolve HTML renderizado, não dados, e chega a centenas de milhares de caracteres
por chamado. Raspar isso seria frágil e caro, então foi descartada.

O primeiro ciclo é sempre silencioso: sem retrato anterior não há mudança, e avisar
sobre tudo que já existia seria ruído. Falha de rede ou de autenticação preserva o
retrato anterior, para não gerar diferenças falsas no ciclo seguinte.

Sai no máximo uma notificação por ciclo, agregando as mudanças.

### Filtro de situações

O filtro decide o que é listado e o que vira aviso, não o que é consultado.
Um chamado que sai da faixa monitorada ainda gera um aviso, porque a comparação
leva em conta a situação anterior. O padrão monitora 1, 2 e 5, as situações que
ainda podem se mover.

## Configuração e persistência

| O quê | Onde (macOS) | Observação |
|---|---|---|
| Tokens | Keychain, serviço `br.gov.saude.citsmart-watch.native.tokens` | JSON com access, refresh e validade |
| Preferências | UserDefaults, chave `settings` | JSON de `Settings` |
| Retrato | `~/Library/Application Support/CITSmartWatch/snapshot.json` | permissão 0600, sem credenciais |

`Settings` guarda a configuração do servidor (`oidc`), o filtro de situações, o
limite de itens no menu, o intervalo do ciclo e a marca de servidor configurado.
A decodificação é tolerante campo a campo: campo novo não invalida o que já estava
salvo.

Nenhum endereço fica fixo no código como valor obrigatório. Os padrões apontam para
a instalação do DATASUS, mas tudo é editável em Preferências -> Configurar servidor.
Trocar portal, SSO, `client_id` ou `redirect_uri` encerra a sessão automaticamente,
porque a credencial só vale onde foi emitida.

## Notas de interface que valem para o porte

- O item de menu que abre submenu não pode mudar de posição enquanto o submenu está
  aberto. No macOS o realce fica preso na coordenada antiga. Por isso as ações ficam
  acima da lista, que é a parte que muda de tamanho.
- Trocar itens do menu por objetos novos durante a exibição também desloca o realce.
  A atualização reaproveita os itens existentes e só insere ou remove quando a
  quantidade muda.
- Login sem retorno visível não serve: o menu está fechado nesse momento. Ao concluir,
  o app notifica e abre o menu com o resultado da primeira consulta.

## Porte para outras plataformas

Reaproveitável sem mudança de lógica:

- fluxo OIDC com PKCE
- troca de token por sessão de cookie
- rotas, corpos de requisição e mapeamento de campos
- regras de comparação e assinatura de mudança
- modelo de configuração

A reescrever por plataforma:

| Peça | macOS | Windows | Linux |
|---|---|---|---|
| Ícone de bandeja e menu | NSStatusItem | NotifyIcon ou WinUI | AppIndicator ou StatusNotifierItem |
| Janela de login | WKWebView | WebView2 | WebKitGTK |
| Credencial | Keychain | DPAPI ou Credential Manager | Secret Service ou libsecret |
| Notificação | UserNotifications | Toast do Windows | libnotify |
| Preferências | UserDefaults | arquivo JSON ou registro | arquivo JSON em XDG_CONFIG_HOME |

Ícones prontos em `Resources/icon`: `icon.ico` para Windows, PNG por tamanho para
`hicolor` no Linux, `icon.svg` colorido e `icon-mono.svg` com `currentColor` para
temas claro e escuro.

Ponto de atenção no porte: a captura do código OAuth depende de interceptar a
navegação até o `redirect_uri`, já que o cliente registrado não aceita esquema
próprio. Cada motor de webview expõe isso de um jeito. A alternativa definitiva é
registrar um `redirect_uri` com esquema próprio junto ao administrador do SSO.

## Limitações conhecidas

1. O SVG foi vetorizado a partir de um PNG do logotipo. É aproximação por curvas,
   não o vetor original.
2. Só chamados do solicitante logado.
3. Um chamado novo aparece no primeiro ciclo após entrar na listagem, não na hora.
4. Mudança que não altere nenhum dos quatro campos da assinatura passa despercebida.
5. O nome da instalação é definido por quem configura. O portal não expõe isso de
   forma confiável.
