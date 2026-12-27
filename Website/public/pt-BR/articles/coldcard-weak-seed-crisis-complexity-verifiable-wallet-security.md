# O que aconteceu com a Coldcard

Oath Research · September 3, 2026

https://oathwallet.org/pt-BR/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite: aviso de segurança da Coldcard — versões afetadas, escopo da entropia, versões corrigidas e orientações de migração.

A Coinkite, em seu [aviso oficial](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/), informa que o firmware afetado utilizava um caminho defeituoso de geração de sementes. As sementes de carteiras criadas em dispositivos Mk2 ou Mk3 com firmware da versão 4.0.1 a 4.1.9 estavam em risco, salvo se tivesse sido acrescentada entropia suficiente proveniente de lançamentos de dados privados e independentes, ou se uma passphrase BIP39 forte e exclusiva tivesse criado uma barreira adicional. O aviso também abrange sementes geradas em dispositivos Mk4, Mk5 e Q antes das respectivas versões corrigidas dos canais padrão ou Edge. Para esses dispositivos posteriores, a Coinkite informou cerca de 72 bits de entropia, em vez dos 128 bits pretendidos.

A falha teve origem em um firmware lançado em março de 2021 e permaneceu latente durante anos. A proteção do hardware funcionou sobre o segredo que recebeu; o problema foi que o processo de geração do segredo não forneceu a incerteza esperada. Assim que um invasor podia enumerar sementes plausíveis a um custo viável, a blockchain pública fornecia um teste perfeito de pertinência: derivar endereços, procurar valores e assinar com qualquer chave recuperada. Não eram necessários uma solicitação de phishing, uma sessão USB, uma embalagem roubada nem acesso físico.

Uma semente de carteira não é segura porque parece aleatória para uma pessoa. Ela é segura quando nenhum adversário consegue distinguir nem enumerar, de modo viável, as possibilidades subjacentes. Cada bit de entropia duplica o espaço de busca. Passar de 128 bits para 72 bits não torna uma semente “um pouco mais fraca”; elimina 56 duplicações de trabalho. Um espaço de busca efetivo ainda menor transforma uma busca astronomicamente impossível em um projeto de engenharia.

As palavras de recuperação continuam sintaticamente válidas. Os endereços parecem comuns. O hardware assina normalmente. Os backups são restaurados corretamente. Trata-se de uma falha silenciosa: todo ritual visível pode ser concluído com êxito quando a premissa de segurança já desmoronou. É precisamente por isso que a geração de números aleatórios exige testes determinísticos da integração, instrumentação em dispositivos reais ao redor da fonte de entropia e evidências de lançamento que vinculem o código-fonte revisado ao firmware distribuído.

## Atualizar o firmware não corrige uma semente antiga

O firmware corrigido corrige a geração futura de sementes; não pode acrescentar entropia retroativamente a uma semente que já existe. Uma carteira restaurada a partir dessa semente em um novo hardware continua controlada pelo mesmo segredo vulnerável. Substituir o invólucro metálico, instalar um aplicativo móvel ou transferir as palavras para outra marca não altera a chave. Os fundos precisam ser transferidos para endereços derivados de uma semente recém-gerada e protegida de forma independente.

Conforme verificado em 3 de setembro de 2026, a página de status da Coldcard indicava Mk4/Mk5 padrão 5.6.1 e Q padrão 1.5.1Q como as versões padrão recomendadas. As versões mínimas corrigidas eram Mk2/Mk3 4.2.0 ou posterior; Mk4/Mk5 padrão 5.6.0 ou posterior; Q padrão 1.5.0Q ou posterior; Mk4/Mk5 Edge 6.6.0X ou posterior; e Q Edge 6.6.0QX ou posterior. Os canais de lançamento importam: uma versão Edge numericamente superior não equivale automaticamente a uma versão padrão corrigida.

### Se houver a possibilidade de você ter sido afetado

- 

Determine o modelo, o canal de lançamento, o firmware usado quando a semente foi gerada e se a exceção oficial relativa a lançamentos independentes de dados se aplica claramente. Em caso de dúvida, trate a semente como afetada.

- 

Siga apenas as instruções oficiais. Abra diretamente o aviso e a página de status de segurança da Coldcard, verifique o firmware assinado e os hashes publicados e rejeite qualquer “ajuda para migração” não solicitada. Nenhum prestador legítimo de assistência precisa de sua frase de recuperação.

- 

Crie uma semente inteiramente nova em um ambiente corrigido. Não edite, embaralhe nem acrescente palavras à frase antiga. Uma nova carteira precisa de nova entropia. Para um saldo significativo, considere uma implementação independente ou uma política de múltiplas assinaturas corretamente projetada, para que o caminho de geração de sementes de um único fornecedor não seja a única raiz de confiança.

- 

Verifique a recuperação antes de depositar fundos. Registre o backup de forma privada, realize a recuperação em um processo controlado e confirme a impressão digital pública esperada ou o endereço de recebimento esperado. Um backup que nunca foi testado é uma suposição.

- 

Transfira primeiro um pequeno valor de teste; depois, o restante. Verifique o destino e a confirmação antes de transferir o saldo integral. Evite improvisar com pressa, mas não confunda um procedimento sereno com permissão para adiar a migração de uma semente exposta.

- 

Aposente a semente antiga. Uma atualização de firmware e uma passphrase forte acrescentada posteriormente não a corrigem. Guarde os registros necessários para fins tributários ou jurídicos sem conservar cópias desnecessárias do segredo.

A Coinkite afirma que pelo menos 50 lançamentos de dados não viciados, independentes e privados, no fluxo Add Dice Rolls afetado, forneceram, por si sós, pelo menos 128 bits de entropia; 99 ou mais forneceram cerca de 256 bits. As condições exatas importam. Se a sequência foi registrada, observada, enviesada, não independente ou incerta, não invente segurança a partir da contagem. Uma passphrase BIP39 forte e preexistente pode acrescentar uma barreira, mas a Coinkite ainda recomenda a migração e não afirma que uma passphrase corrige a semente.

## Como a Oath protege suas chaves

A Oath se baseia em uma arquitetura de custódia diferente: um aplicativo para iPhone e iPad com código-fonte disponível, em vez de um dispositivo dedicado de assinatura em hardware. O [repositório público](https://github.com/OathWallet/oath-wallet) disponibiliza o cliente móvel e as instruções de compilação sob a licença MIT. O [modelo de segurança publicado](https://oathwallet.org/data/security-model.json) declara que os segredos da carteira são armazenados por meio do Keychain do iOS no escopo do aplicativo, com proteção restrita a este dispositivo, enquanto o banco de dados local mantém referências opacas, e não frases de recuperação ou chaves privadas. As transações são construídas e assinadas no dispositivo antes que os dados assinados sejam enviados à infraestrutura de rede.

A documentação da Apple sobre [segurança da plataforma](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) descreve assinatura obrigatória de código, desenvolvedores identificados, revisão automatizada e humana da App Store, sandboxing e verificação compulsória de assinaturas em tempo de execução. Sua [documentação do Keychain](https://support.apple.com/guide/security/secb0694df1a/1/web/1) descreve a proteção individual de cada item e a participação do Secure Enclave no gerenciamento das chaves do Keychain. Esses são controles reais da plataforma. Não significam que as chaves privadas de blockchain da Oath sejam, elas próprias, chaves do Secure Enclave, e a Oath não faz essa afirmação.

### Registros de versões

A [página de segurança](https://oathwallet.org/security) da Oath explica como as chaves são armazenadas e traz links para os registros de versões.

Cada análise indica a versão do código, os testes realizados e os resultados.

Compare a versão que você usa com a versão analisada.

Na Oath, você confere e assina transações no seu dispositivo.

Continue com os guias da Oath sobre [Create your first wallet](https://help.oathwallet.org/articles/create-wallet), [passphrases BIP39](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet), [o modelo de segurança de autocustódia](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model) e [controles de código de acesso e privacidade do aplicativo](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy).

## Fontes primárias e técnicas

- 

[Coinkite: aviso de segurança da Coldcard](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) — versões afetadas, escopo da entropia, versões corrigidas e orientações de migração.

- 

[Coldcard: status atual de segurança](https://coldcard.com/security/status) — versões atuais, escopo da validação independente, limitações e status do post-mortem.

- 

[Segurança da Plataforma Apple: segurança de apps e assinatura de código](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) — distribuição no iOS, sandboxing e controles de integridade em tempo de execução.
