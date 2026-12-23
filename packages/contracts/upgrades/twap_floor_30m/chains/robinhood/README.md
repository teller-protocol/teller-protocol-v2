# Robinhood (chain 4663) helper

The live helper 0xD90151ce4603fa18624451BA3b2b0D7D75c5dCA3 is a 0.8.24 build (optimizer 200, evm paris),
so the shared 0.8.11 floor helper does not fit here.

Built from the helper's verified source with one line added at the top of getSqrtTwapX96:

    if (twapInterval < 1800) twapInterval = 1800;

- Unpatched rebuild matches the live helper byte for byte (3,989 bytes).
- Patched runtime: 4,011 bytes, keccak d91d66c768ccefb77257d5fbd249748dfa7d5797c6e54377a1a6cae9784c2834.
- Pool impl 0x629f52b5... (LenderCommitmentGroup_Pool_V2, 0.8.24) takes the helper as its 4th constructor argument.
