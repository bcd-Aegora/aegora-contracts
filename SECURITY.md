# Contract Security Checklist

- [ ] roles documented
- [ ] unauthorized caller tests
- [ ] zero-address checks
- [ ] invalid-state tests
- [ ] pause/emergency behavior tested if present
- [ ] reentrancy considered when external/value calls exist
- [ ] events emitted
- [ ] no PII/secrets/raw prompts on-chain
- [ ] compiler pinned
- [ ] dependencies locked
- [ ] deployment addresses recorded
- [ ] ABI exported after interface change
