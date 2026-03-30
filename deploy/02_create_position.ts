import { HardhatRuntimeEnvironment, HttpNetworkConfig } from "hardhat/types";
import { Wallet, Provider } from "zksync-ethers";
import { Deployer } from "@matterlabs/hardhat-zksync-deploy";
import * as ethers from "ethers";
import * as dotenv from "dotenv";

dotenv.config();

/**
 * Deploy Script 2: Create a Uniswap V3 position using the deployed proxy
 *
 * Prerequisites: Run 01_deploy.ts first and populate TOKEN_A and PROXY in .env
 *
 * Usage:
 *   npx hardhat deploy --network zkSyncSepolia --script deploy/02_create_position.ts
 */
export default async function (hre: HardhatRuntimeEnvironment) {
  const PROXY = process.env.PROXY as string;
  const TOKEN_A = process.env.TOKEN_A as string;
  const WETH = "0x53F7e72C7ac55b44c7cd73cC13D4EF4b121678e6";

  if (!PROXY || !TOKEN_A) {
    throw new Error("PROXY and TOKEN_A must be set in .env (run 01_deploy.ts first)");
  }

  // ─────────────────────────── Position parameters ──────────────────────────
  // Full-range ticks (divisible by 60 for 0.3% fee tier)
  const TICK_LOWER = -887220;
  const TICK_UPPER = 887220;
  const LIQUIDITY = 10_000n;
  const ETH_AMOUNT = ethers.parseEther("0.001");    // 0.001 ETH
  const TOKEN_AMOUNT = ethers.parseEther("10");     // 10 tokenA

  const provider = new Provider((hre.network.config as HttpNetworkConfig).url);
  const wallet = new Wallet(process.env.PRIVATE_KEY as string, provider);
  const deployer = new Deployer(hre, wallet);

  // Load ABI from artifacts
  const pmArtifact = await deployer.loadArtifact("PositionManager");
  const mockArtifact = await deployer.loadArtifact("MockERC20");

  const pm = new ethers.Contract(PROXY, pmArtifact.abi, wallet);
  const tokenA = new ethers.Contract(TOKEN_A, mockArtifact.abi, wallet);

  const wethIsToken0 = (await pm.token0()).toLowerCase() === WETH.toLowerCase();

  const amount0Max = wethIsToken0 ? ETH_AMOUNT : TOKEN_AMOUNT;
  const amount1Max = wethIsToken0 ? TOKEN_AMOUNT : ETH_AMOUNT;

  // ─────────────────────────── 1. Approve tokenA ────────────────────────────
  console.log("\n1. Approving tokenA...");
  const approveTx = await tokenA.approve(PROXY, TOKEN_AMOUNT);
  await approveTx.wait();
  console.log("   tokenA approved");

  // ─────────────────────────── 2. Call deposit() ────────────────────────────
  console.log("\n2. Calling deposit() to create a Uniswap V3 position...");
  const depositTx = await pm.deposit(
    TICK_LOWER,
    TICK_UPPER,
    LIQUIDITY,
    amount0Max,
    amount1Max,
    { value: ETH_AMOUNT }
  );
  const receipt = await depositTx.wait();
  console.log(`   Tx hash: ${receipt.hash}`);

  // ─────────────────────────── 3. Read position ─────────────────────────────
  const position = await pm.positions(wallet.address);
  console.log("\n─────────────────────────────────────────────────────────");
  console.log("  POSITION CREATED:");
  console.log(`  tickLower:  ${position.tickLower}`);
  console.log(`  tickUpper:  ${position.tickUpper}`);
  console.log(`  liquidity:  ${position.liquidity.toString()}`);
  console.log("─────────────────────────────────────────────────────────\n");
}
