# Repository memory — PlumbobRev (CodeByEl/codebyel)

Notas de trabalho do agente. **Não faz parte do app nem do release**; não incluir em zips publicados.

## Estado

- Versão em preparação: **2.0.1** (build 20001). Ainda não publicada; data alvo do release: 2026-12-25.
- IPA gerado como `PlumbobRev_v<version>.ipa` (`tools/package_ios.py:117`).
- `CFBundleShortVersionString` / `CFBundleVersion` vêm de `PLUMBOBREV_VERSION` / `PLUMBOBREV_BUILD` (defaults 2.0.1 / 20001).
- Workflow é manual: Actions → *Compilar IPA* → *Run workflow*.

## Estrutura do launcher (ios/ios_launcher.m)

9 cards, distribuídos em 6 abas por um mapa fixo e frágil:

```
page[] = {0, 2, 1, 3, 5, 5, 4, 2, 0}   // ordem dos cards: arquivos, ajustes, expansões,
                                        // backups, créditos, licenças, tamanho, controles, assinatura
```

Cards são descobertos por `[v.subviews.firstObject isKindOfClass:UIVisualEffectView.class]`; inserir um card
sem ajustar `page[]` quebra a distribuição silenciosamente.

## Backlog 2.0.2 — aprovado pelo autor

Direção **B — 5 abas**: `Início · Jogo · Saves · Ajustes · Sobre`

- **Início:** status + Play + arquivos do jogo.
- **Jogo:** expansões, tamanho do jogo, referência de controles.
- **Saves:** perfis, saves, backups (como hoje).
- **Ajustes:** idioma, performance, FPS HUD, resolução, tamanho da interface, atualizações, cache.
- **Sobre:** créditos, licenças, versão.

Problemas a resolver no caminho:

1. Ajustes está sobrecarregada (9 controles + tabela de controles).
2. Aba "Tamanho" tem um único rótulo.
3. Controles dentro de Ajustes (é referência, não configuração).
4. `BACKUP & SAVES` e a aba `Saves` não são localizados.
5. Trocar `page[]` por `addCard:title:content:tab:` explícito.

## Convenções que já valem

- Substituição de arquivo inteiro é preferida pelo autor (ele cola/sobe manualmente; o token do sandbox não tem push).
- Textos do app em PT/EN/ES via `L(@"pt", @"en", @"es")` (função em `ios_launcher.m:197`, declarada em `:34`).
- Release descriptions em inglês, com linha de disclosure de IA na primeira linha.
