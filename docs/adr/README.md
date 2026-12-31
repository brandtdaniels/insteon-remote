# Decision records

One record for each decision that outlives its pull request. A record says what holds, why, what follows and where that comes from. A decision that changes gets its record rewritten, and the history keeps the old one. What isn't known is said to be unknown.

Decisions that span the library and server are in [swift-insteon](https://github.com/brandtdaniels/swift-insteon/tree/main/docs/adr).

- [iroh is the first remote transport](0001-iroh-first.md)
- [The transport carries bytes and knows no Insteon](0002-transport-carries-bytes.md)
- [The iroh code lives apart from swift-insteon](0003-separate-repository.md)
- [A phone is tested from a web page, with no app to install](0004-safari-page-for-phones.md)
- [No AI tool authors a commit](0005-no-ai-commits.md)
- [The transport limits what a client can hold, without knowing who it is](0006-limits-before-authentication.md)
