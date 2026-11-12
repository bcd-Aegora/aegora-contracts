# Contract Security Checklist

- [x] roles documented (`REGISTRAR` / `AUTHORIZER` / `SETTLER` / `PAUSER` + admin)
- [x] unauthorized caller tests
- [x] zero-address checks
- [x] invalid-state tests (replay, mismatch, expiry, revoke)
- [x] pause/emergency behavior tested if present
- [x] reentrancy considered when external/value calls exist (PaymentManager holds no funds / no token calls)
- [x] events emitted
- [x] no PII/secrets/raw prompts on-chain
- [x] compiler pinned (`0.8.28`)
- [x] dependencies locked (`package-lock.json`)
- [ ] deployment addresses recorded (per environment after deploy)
- [x] ABI exported after interface change (`artifacts-export/`)
