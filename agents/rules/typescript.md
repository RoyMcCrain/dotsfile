---
trigger: always_on
---

# TypeScript Rule

## TypeScript Style

- `null` より `undefined` を優先する。
- 返り値の型注釈は原則書かず、型推論に任せる。
- 型チェックが必要な場合は `satisfies` を使う。
- 関数は `function` より arrow function を優先する。
- コンポーネントの Props は `interface` を使う。
- `else if` はなるべく使わず early return する。
- 三項演算子は1段階までにし、ネストするなら変数代入か `if` 文に分ける。
- `let` より `const` を使う。
- immutable な実装を好む。
- 関数切り出しは「複数箇所で使う」または「名前を付けると意図が明確になる」場合だけ行う。
- 1箇所でしか使わない処理は、原則インラインで書く。
