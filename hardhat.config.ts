import { HardhatUserConfig } from "hardhat/config";

import "@matterlabs/hardhat-zksync-deploy";
import "@matterlabs/hardhat-zksync-solc";
import "@matterlabs/hardhat-zksync-verify";
import "@matterlabs/hardhat-zksync-upgradable";

import * as dotenv from "dotenv";

dotenv.config();

const config: HardhatUserConfig = {
  defaultNetwork: "zkSyncSepolia",

  networks: {
    // zkSync Era Sepolia testnet
    zkSyncSepolia: {
      url: "https://sepolia.era.zksync.dev",
      ethNetwork: "sepolia",
      zksync: true,
      // Verification URL for the native zkSync block explorer
      verifyURL: "https://explorer.sepolia.era.zksync.dev/contract_verification",
    },
  },

  // zksolc compiler settings
  zksolc: {
    version: "1.5.15",
    settings: {
      optimizer: {
        enabled: true,
        runs: 200,
      },
    },
  },

  solidity: {
    version: "0.8.28",
    settings: {
      evmVersion: "cancun",
      optimizer: {
        enabled: true,
        runs: 200,
      },
    },
  },

  paths: {
    sources: "contracts",
    tests: "test-hh",
    cache: "cache-hh",
    artifacts: "artifacts-hh",
  },
};

export default config;
