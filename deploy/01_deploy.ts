import { HardhatRuntimeEnvironment, HttpNetworkConfig } from "hardhat/types";
import { Wallet, Provider } from "zksync-ethers";
import { Deployer } from "@matterlabs/hardhat-zksync-deploy";
import * as ethers from "ethers";
import * as dotenv from "dotenv";

dotenv.config();

/**
 * Deploy Script 1: Deploy MockERC20 (tokenA) + PositionManager as UUPS proxy
 *
 * Uses hre.zkUpgrades.deployProxy() as documented at:
 * https://docs.zksync.io/zksync-network/tooling/hardhat/plugins/hardhat-zksync-upgradable
 *
 * Usage:
 *   npx hardhat deploy --network zkSyncSepolia --script deploy/01_deploy.ts
 */
export default async function (hre: HardhatRuntimeEnvironment) {
  const FACTORY = "0x9905182472b721B487C7AB119318FeC16D462cF2";
  const WETH    = "0x53F7e72C7ac55b44c7cd73cC13D4EF4b121678e6";
  const FEE     = 3000;

  const provider = new Provider((hre.network.config as HttpNetworkConfig).url);
  const wallet   = new Wallet(process.env.PRIVATE_KEY as string, provider);
  const deployer = new Deployer(hre, wallet);

  // ─────────────────────────── 1. Deploy MockERC20 (tokenA) ──────────────────
  console.log("\n1. Deploying MockERC20 (tokenA)...");
  const mockArtifact = await deployer.loadArtifact("MockERC20");
  const mockERC20    = await deployer.deploy(mockArtifact, ["Asset A", "ASTA", 18]);
  await mockERC20.waitForDeployment();
  const tokenAAddress = await mockERC20.getAddress();
  console.log(`   MockERC20 (tokenA): ${tokenAAddress}`);

  // Mint tokens to the deployer
  const mintTx = await mockERC20.mint(wallet.address, ethers.parseEther("1000000"));
  await mintTx.wait();
  console.log(`   Minted 1,000,000 ASTA to ${wallet.address}`);

  // ─────────────────────────── 2. Calculate sqrtPriceX96 ─────────────────────
  // 1 ETH = 10,000 tokenA
  const Q96 = ethers.getBigInt("0x1000000000000000000000000"); // 2^96
  let sqrtPriceX96: bigint;
  if (WETH.toLowerCase() < tokenAAddress.toLowerCase()) {
    sqrtPriceX96 = BigInt(100) * Q96;   // WETH is token0: sqrt(10000) * Q96
  } else {
    sqrtPriceX96 = Q96 / BigInt(100);   // tokenA is token0: sqrt(1/10000) * Q96
  }
  console.log(`\n   sqrtPriceX96: ${sqrtPriceX96}`);

  // ─────────────────────────── 3. Deploy PositionManager via UUPS proxy ───────
  // Per docs: hre.zkUpgrades.deployProxy(wallet, artifact, initArgs, options)
  console.log("\n2. Deploying PositionManager as UUPS proxy...");
  const pmArtifact = await deployer.loadArtifact("PositionManager");

  const proxy = await hre.zkUpgrades.deployProxy(
    deployer.zkWallet,
    pmArtifact,
    [FACTORY, WETH, tokenAAddress, FEE, sqrtPriceX96],
    { initializer: "initialize", kind: "uups" }
  );
  await proxy.waitForDeployment();
  const proxyAddress = await proxy.getAddress();
  console.log(`   PositionManager Proxy: ${proxyAddress}`);

  // ─────────────────────────── 4. Read derived pool address ──────────────────
  const pm = new ethers.Contract(proxyAddress, pmArtifact.abi, wallet);
  const poolAddress = await pm.pool();
  console.log(`   Uniswap V3 Pool:       ${poolAddress}`);

  console.log("\n─────────────────────────────────────────────────────────────────");
  console.log("  DEPLOYMENT COMPLETE. Add these to your .env:");
  console.log(`  TOKEN_A=${tokenAAddress}`);
  console.log(`  PROXY=${proxyAddress}`);
  console.log("─────────────────────────────────────────────────────────────────\n");

  // ─────────────────────────── 5. Verify all contracts ───────────────────────
  // Per docs: verify proxy address — upgradable plugin verifies impl + proxy in one shot
  console.log("Verifying MockERC20...");
  try {
    await hre.run("verify:verify", {
      address: tokenAAddress,
      constructorArguments: ["Asset A", "ASTA", 18],
    });
    console.log("MockERC20 verified");
  } catch (e: any) {
    console.log(`  MockERC20: ${e.message}`);
  }

  console.log("\nVerifying PositionManager proxy (impl + proxy in one command)...");
  try {
    await hre.run("verify:verify", {
      address: proxyAddress,
    });
    console.log(" PositionManager impl + proxy verified");
  } catch (e: any) {
    console.log(`  PositionManager: ${e.message}`);
  }
}
