# Runbook proposto — reconciliação de provisionamento (#92)

**Status:** proposta operacional; não executar em produção nem no Supabase DEV.
**Escopo:** orientar a futura operação manual quando a integração Auth/PostgreSQL não puder determinar com segurança o resultado do provisionamento.
**Pré-requisitos para uso:** revisão Tech Lead do SQL draft, migration gerada e aprovada, RPCs aplicadas no Supabase DEV, RPC privilegiada de recuperação implementada e validada, variáveis de criptografia configuradas e CI verde. O projeto SQA adicional não é requisito para continuar o desenvolvimento.

> Este documento não autoriza convites, exclusões de usuários, alterações de dados ou aplicação de migrations. Os adapters e a rota estão versionados na PR #152, mas a persistência ainda está somente em SQL draft; portanto, os passos abaixo continuam não executáveis.

## 1. Regras invariáveis

1. Nunca repetir convite quando o resultado da chamada Auth for desconhecido.
2. Nunca localizar ou excluir uma identidade apenas por igualdade de e-mail.
3. Nunca excluir identidade cuja criação pela operação não esteja comprovada por identificador/correlação persistente.
4. Nunca excluir identidade se o convite já foi aceito ou se o estado de aceite não puder ser confirmado.
5. Nunca compensar quando o resultado da transação PostgreSQL for desconhecido.
6. Nunca marcar uma operação como concluída sem confirmação do commit de perfil, vínculo e auditoria na mesma transação.
7. Nunca considerar reconciliação registrada sem confirmação da persistência do estado correspondente.
8. Não alterar registros históricos ou executar limpeza em massa para resolver uma operação individual.

## 2. Classificação dos cenários

| Cenário observado | Tratamento obrigatório |
|---|---|
| Operação já completed e mesma chave/hash | Retornar replay; não chamar Auth novamente |
| Mesma chave com hash diferente | Retornar conflito; preservar operação original |
| Auth informa e-mail já cadastrado (rejeição definitiva) | Marcar operação `rejected` com ator/claim validados; responder HTTP 409; não criar perfil/vínculo nem iniciar reconciliação manual |
| Outra requisição mantém claim válido | Retornar em andamento; não executar efeitos colaterais |
| Auth retorna resultado desconhecido/timeout | manual_reconciliation_required; não repetir convite |
| Auth criou identidade, mas persistência do auth_user_id falhou | Não iniciar gravações de domínio; reconciliar a identidade por correlação comprovada |
| RPC PostgreSQL confirmou rollback | Avaliar compensação somente se a identidade for comprovadamente criada pela operação e o convite não tiver sido aceito |
| RPC PostgreSQL teve resultado desconhecido | Não excluir identidade; verificar o estado transacional antes de qualquer retomada |
| Auditoria falhou dentro da transação | Exigir rollback integral de perfil e vínculo; não concluir operação |
| Exclusão Auth teve resultado desconhecido ou inseguro | Manter reconciliação manual; não repetir exclusão cegamente |
| Persistência do estado terminal falhou | Não declarar sucesso/compensação; manter reconciliação manual |

## 3. Evidências mínimas para análise

O adapter server-side permite consultar, sem expor PII desnecessária:

- identificador imutável da operação e chave de correlação;
- estado atual, hash do payload, tentativas e timestamps;
- ator administrativo que iniciou a operação;
- auth_user_id, quando já persistido, somente em ferramenta interna server-side privilegiada;
- resultado conhecido da chamada Auth e da RPC PostgreSQL, somente em ferramenta interna server-side privilegiada;
- confirmação de geração/persistência do link, sem revelar o link ou token em ferramentas de status;
- estado de aceite do convite;
- prova de que a identidade Auth foi criada por aquela operação;
- existência de perfil, vínculo organizacional e evento de auditoria correspondentes.

O e-mail e o link de primeiro acesso usados para reconciliação devem permanecer cifrados com AES-256-GCM, com AADs distintos. A RPC/rota de status acessível ao administrador retorna somente status, fase, indicadores booleanos e código sanitizado; nunca retorna Auth ID, envelopes cifrados ou recibo do provedor. A reemissão ocorre exclusivamente por RPCs de `service_role`, com `actor_user_id` igual ao administrador original e estado `completed`; o backend descriptografa o e-mail, confirma que a identidade Auth original continua não confirmada e vinculada à operação, gera novo token para a mesma identidade, persiste o envelope cifrado e devolve o link com `Cache-Control: no-store`. Nenhum usuário ou vínculo é recriado. A geração inicial registra `employee.first_access_link_generated` e cada reemissão registra `employee.first_access_link_reissued` na auditoria central, sem link/token/envelope. A RPC de status permanece sem acesso a tokens/envelopes. Logs e comentários de incidentes não devem conter e-mail em texto puro, tokens, links de convite, chaves ou credenciais.

## 4. Sequência de decisão manual

1. Identificar a operação pelo ID imutável, nunca por busca aproximada de e-mail.
2. Consultar o estado persistido e coletar as evidências mínimas acima.
3. Se o estado Auth ou PostgreSQL continuar ambíguo, manter bloqueio e escalar para o Tech Lead; não executar retry, exclusão ou alteração manual. Revisão SQA adicional não é pré-requisito para o escopo básico aprovado.
4. Se o commit de domínio e auditoria estiver confirmado, reconciliar apenas o estado operacional para completed por mecanismo autorizado e idempotente.
5. Se o rollback estiver confirmado, verificar propriedade da identidade e não aceite do convite. Somente com ambas as provas poderá ser considerada a compensação Auth.
6. Se o convite tiver sido aceito, ou se a propriedade/aceite não puderem ser provados, não excluir a identidade; encaminhar para decisão administrativa específica.
7. Registrar a decisão e sua evidência na auditoria central aprovada, sem criar log paralelo.
8. Revalidar que perfil, vínculo, auditoria e estado operacional ficaram consistentes antes de liberar nova tentativa.

## 5. Critérios para encerrar a reconciliação

Uma operação só pode sair de reconciliação quando houver uma destas conclusões comprovadas:

- **Concluída:** identidade e link de primeiro acesso válidos, perfil e vínculo corretos, auditoria confirmada e estado operacional completed.
- **Compensada:** rollback confirmado, identidade criada pela própria operação, convite não aceito, exclusão confirmada e estado compensated.
- **Pendente de decisão:** qualquer evidência ausente, ambígua ou contraditória. Manter manual_reconciliation_required e não permitir retry automático.

## 6. Testes obrigatórios antes de habilitar o procedimento

- Timeout Auth antes e depois de criação da identidade.
- Falha ao persistir auth_user_id.
- Timeout/resultado desconhecido da RPC PostgreSQL.
- Rollback confirmado por falha de auditoria.
- Convite já aceito antes de uma tentativa de compensação.
- Identidade preexistente com mesmo e-mail, mas sem prova de propriedade pela operação.
- Exclusão Auth com resultado desconhecido.
- Falha ao persistir cada estado terminal.
- Duas requisições concorrentes com a mesma chave e payload.
- Repetição da reconciliação sem duplicar convite, vínculo ou evento de auditoria.

**Gate de liberação:** este runbook só passa a ser operacional após revisão do Tech Lead, migration funcional versionada e aprovada, RPCs aplicadas no Supabase DEV em janela autorizada, caminho privilegiado server-side implementado e validado, configuração das variáveis de criptografia e CI geral verde. Projeto SQA adicional não é requisito do escopo básico aprovado. Não aplicar no Supabase Production.


## 7. Estado atual

A implementação da rota e dos adapters está em andamento na PR #152. O SQL da tabela operacional/RPC está em `docs/contracts/employee-provisioning-issue-92-migration-draft.sql`, ainda não é uma migration aplicada. A RPC acessível ao administrador é status-only; não há consulta PostgREST que retorne Auth ID, e-mail/link cifrados ou tokens. A reemissão controlada do link está implementada por endpoint server-side e RPCs exclusivas de `service_role`, limitada ao ator original, a operações concluídas e à identidade Auth ainda não confirmada. O link é disponibilizado manualmente somente ao administrador autenticado que iniciou a operação; não existe envio automático. Até validar integralmente #92/#93 e aplicar as RPCs em janela DEV autorizada, não executar provisionamentos reais.

## 8. Reemissão concorrente e rejeição definitiva (29/11/2026)

- Antes de gerar novo token, o endpoint deve adquirir uma lease exclusiva por operação por RPC `service_role`. A persistência do novo envelope valida o mesmo claim e o estado Auth ainda não confirmado; o update do envelope e a auditoria são atômicos.
- A lease tem expiração de 10 minutos para recuperação após queda do processo. Uma solicitação que não detém o claim atual não pode gerar nem persistir novo token.
- Rejeição Auth por e-mail já cadastrado não é resultado ambíguo: deve encerrar a operação em estado terminal `rejected`, com `failure_code=email_already_registered`, desde que a identidade ainda não tenha sido criada/persistida. Não converter esse cenário em reconciliação manual.
