# zkSync Era Uniswap V3 Position Manager

This repository contains a UUPS-upgradeable Uniswap V3 Position Manager targeting **zkSync Era Sepolia**, using the **Hardhat** toolchain.

---

## Hardhat Setup

### Prerequisites

- Node.js v18+ ([install via nvm](https://github.com/nvm-sh/nvm))
- A wallet with zkSync Era Sepolia ETH ([faucet](https://docs.zksync.io/ecosystem/network-faucets))

### 1. Install Dependencies

```bash
npm install
```

### 2. Configure Environment

```bash
cp .env.example .env
```

Populate `.env` with your `PRIVATE_KEY`. After running the deploy script, also fill in `PROXY` and `TOKEN_A`.

### 3. Compile Contracts

```bash
npx hardhat compile
```

### 4. Deploy

The deploy script automatically deploys both `MockERC20` and the `PositionManager` UUPS proxy to the zkSync native testnet:

```bash
npx hardhat deploy-zksync --network zkSyncSepolia --script 01_deploy.ts
```

After deployment, copy `PROXY` and `TOKEN_A` from the terminal output into your `.env`, then create a position:

```bash
npx hardhat deploy-zksync --network zkSyncSepolia --script 02_create_position.ts
```

---

## Contract Verification (Manual Flattening)

Current versions of the zkSync Block Explorer strictly reject standard JSON API compiler payloads if *any* file inside `node_modules` uses `../` paths in its `import` statement (which `OpenZeppelin` heavily utilizes). Attempting standard verification via `hardhat-zksync-verify` may fail with `Source path is not allowed: import with absolute or traversal path`.

To successfully verify, **flatten** the contracts and upload them manually:

### 1. Flatten the Contracts

Use Hardhat to generate single-file versions without any import directives:

```bash
npx hardhat flatten contracts/PositionManager.sol > flat_PositionManager.sol
npx hardhat flatten lib/openzeppelin-contracts/contracts/proxy/ERC1967/ERC1967Proxy.sol > flat_ERC1967.sol
npx hardhat flatten contracts/mock/MockERC20.sol > flat_MockERC20.sol
```

### 2. Verify on Explorer UI

1. Go to the [zkSync Sepolia Explorer](https://explorer.sepolia.era.zksync.dev/).
2. Look up your deployed contract address (Implementation or MockERC20).
3. Under the **Contract** tab, click **Verify Smart Contract**.
4. Select **Solidity (Single file)** compiler method.
5. Set exactly the same compiler variables (e.g. `v0.8.28`, `cancun`).
6. Paste the contents of your `flat_*.sol` file.

*Note: You may need to remove duplicate `SPDX-License-Identifier` and `pragma solidity` tags from the flattened file contents before submitting them to the UI.*

---

## Project Structure

```
contracts/          # Solidity contracts
├── PositionManager.sol
├── interfaces/
│   └── IWETH9.sol
└── mock/
    └── MockERC20.sol
deploy/             # Hardhat TypeScript deployment & interaction scripts
hardhat.config.ts   # Configuration
```

---

## Key Addresses

| Contract | Address |
|---|---|
| UniswapV3Factory (zkSync Sepolia) | `0x9905182472b721B487C7AB119318FeC16D462cF2` |
| WETH9 (zkSync Sepolia) | `0x53F7e72C7ac55b44c7cd73cC13D4EF4b121678e6` |
