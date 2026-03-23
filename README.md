# Patron Hook

Patron Hook is a Uniswap V4 hook that turns liquidity into a funding mechanism. When you provide liquidity to a Patron pool, the trading fees your capital generates go to a beneficiary — an artist, an open-source project, a cause — instead of to you. You keep your principal. You give up the fees. That's the patronage.

## Who is this for?

**Patrons** — you want to support someone with more than a one-time donation. By providing liquidity to a Patron pool, your capital continuously generates fees for the beneficiary. You can withdraw anytime — you just won't earn trading fees while your capital is in the pool.

**Beneficiaries** — creators, developers, organizations — you receive ongoing funding without having to ask for it. Someone sets up a Patron pool with your wallet address, and as long as there's liquidity and trading activity, fees flow to you. You don't need to do anything.

**Traders** — you don't notice anything different. If a Patron pool has competitive liquidity and pricing, Uniswap may route your trade through it automatically. You pay the same fee you'd pay on any other pool.

## How it works

1. A patron **creates a Patron pool** by choosing a token pair, a fee rate, and the beneficiary's wallet address.
2. The pool goes live on Uniswap V4. The patron (and anyone else) **adds liquidity** to it.
3. When traders swap through the pool, the hook **redirects the trading fee** to the beneficiary instead of the LPs.
4. Fees accumulate in the hook contract. **Anyone can trigger a claim** to send them to the beneficiary — no admin, no keeper, no permission needed.
5. Beneficiaries can optionally **donate tokens back** to their patrons as a thank-you, using the built-in donate-to-patrons feature.

## Two ways to use it

### With the Patron frontend (full experience)

The intended way to use Patron Hook is through a dedicated frontend built on the Uniswap Foundation's [scaffold-hook](https://github.com/uniswapfoundation/scaffold-hook) template. This gives you:

- **One-click pool creation** — pick tokens, set a fee rate, enter a beneficiary address. The frontend handles the pool registration and creation in a single transaction.
- **Patron impact tracking** — when you add liquidity through the frontend, it records your address on-chain so the contract can track how much fee revenue your capital has generated. This creates a provable, real-time record of your patronage.
- **Fee claiming and donations** — trigger fee withdrawals or donate tokens to patrons, all from the same interface.

### With the Uniswap UI (basic)

If a Patron pool already exists, anyone can add liquidity to it directly from [app.uniswap.org](https://app.uniswap.org):

1. Go to the Uniswap V4 liquidity page
2. Select the token pair
3. Paste the hook contract address (or use a shared link)
4. Select "Dynamic fee tier"
5. Add liquidity

Your fees will go to the beneficiary just like any other patron. The only limitation is that the Uniswap UI doesn't pass the data needed for on-chain impact tracking — so your patronage contribution won't be recorded in the contract. (It's still visible through event logs and can be calculated offchain.)

**Creating a new pool** from the Uniswap UI is possible but requires a separate contract call to register the beneficiary and fee rate first. The Patron frontend handles this automatically.

## Patron impact

Patron impact can be tracked two ways:

**On-chain (via the frontend):** When you add or remove liquidity through the Patron frontend, the contract records your contribution using a Synthetix-style staking rewards accumulator. You can query your impact at any time — how much fee revenue your capital has helped generate, broken down by token. External systems can read this for leaderboards, token-gating, airdrops, or other recognition.

**Offchain (for everyone):** The contract emits events on every fee collection (`PatronFeesCollected`) and the Uniswap PositionManager emits events on every liquidity change. An indexer, subgraph, or Dune dashboard can correlate these to calculate any patron's impact — regardless of which frontend they used.

## What patrons should know

- **You will not earn trading fees.** That's the whole point. Your fees go to the beneficiary. This is a funding mechanism, not a yield strategy.
- **Your principal is yours.** You can withdraw your liquidity at any time. As with any Uniswap LP position, you're exposed to impermanent loss on the token pair.
- **Each pool has one beneficiary and one fee rate, set permanently.** Once a pool is created, these can't be changed. If you want a different fee rate for the same beneficiary on a different token pair, create a new pool.
- **More liquidity means more trades means more fees.** The pool needs to be competitive for Uniswap's router to send trades through it.

## What beneficiaries should know

- **You don't need to do anything.** Someone else sets up the pool with your wallet address. Fees accumulate automatically.
- **Your address is permanent.** Once a pool is registered with your address, it can't be changed. Make sure the patron uses a wallet you control long-term.
- **Fees accumulate in the traded tokens.** If the pool is USDC/ETH, you'll receive fees in USDC and/or ETH depending on trade direction.
- **Anyone can trigger fee claims.** You don't need to claim yourself — any wallet can call the claim function to send accumulated fees to you.
- **You can give back.** The donate-to-patrons feature lets you send tokens to your current in-range LPs as a thank-you or reward.

## Developer setup

Built with Solidity 0.8.30, Foundry, and Uniswap V4.

```bash
# Install dependencies
npm install

# Build
forge build

# Run tests
forge test -vvv
```

### Project structure

```
src/
  PatronHook.sol              # The hook contract

test/
  PatronHookTest.t.sol        # Test suite (12 tests)

script/
  00_DeployHook.s.sol         # Deploy with CREATE2 salt mining
  01_CreatePoolAndAddLiquidity.s.sol  # Register + create pool + add liquidity
  02_AddLiquidity.s.sol       # Add liquidity to existing pool
  03_Swap.s.sol               # Execute a swap
  04_ClaimFees.s.sol          # Claim accumulated fees
```

### Local deployment

```bash
# Start local chain
anvil

# Deploy hook
forge script script/00_DeployHook.s.sol \
    --rpc-url http://localhost:8545 \
    --private-key <KEY> \
    --broadcast

# Create pool and add liquidity
BENEFICIARY_ADDRESS=0x... forge script script/01_CreatePoolAndAddLiquidity.s.sol \
    --rpc-url http://localhost:8545 \
    --private-key <KEY> \
    --broadcast
```

### Building a frontend

The recommended starting point for a Patron frontend is the Uniswap Foundation's [scaffold-hook](https://github.com/uniswapfoundation/scaffold-hook). It provides:

- Next.js app with wallet connection (wagmi)
- Pool creation, liquidity, and swap UI with hookData input fields
- Auto-generated contract interaction from ABIs
- Local development against Anvil with predeployed V4 contracts

The main customization needed is a pool creation flow that bundles `registerPool` + pool initialization into one user action, and encoding the patron's address into hookData when adding liquidity.

## License

MIT
