// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {IUniswapV3Factory} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Factory.sol";
import {IUniswapV3Pool} from "@uniswap/v3-core/contracts/interfaces/IUniswapV3Pool.sol";
import {IUniswapV3MintCallback} from "@uniswap/v3-core/contracts/interfaces/callback/IUniswapV3MintCallback.sol";

import {TransferHelper} from "@uniswap/v3-periphery/contracts/libraries/TransferHelper.sol";

import {IWETH9} from "./interfaces/IWETH9.sol";

/**
 * @title PositionManager
 * @notice UUPS-upgradeable contract that:
 *   1. Creates and initialises a single Uniswap V3 pool (WETH / tokenA) at construction time.
 *   2. Allows users to deposit ETH + tokenA and mint a V3 liquidity position on that pool directly.
 * @dev Pool creation is internal and happens inside `initialize()`.
 *      The contract implements IUniswapV3MintCallback to pay the pool during minting.
 *      To avoid Uniswap V3 library pragma conflicts with ^0.8.13, this relies on the caller calculating
 *      the exact `liquidity` amount they want to mint off-chain.
 */
contract PositionManager is
    Initializable,
    OwnableUpgradeable,
    UUPSUpgradeable,
    ReentrancyGuardTransient,
    IUniswapV3MintCallback
{
    // ─────────────────────────────────────────────────────────────────────────
    // State
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice The Uniswap V3 factory
    address public factory;

    /// @notice WETH9 on this chain
    address public weth;

    /// @notice The ERC-20 token paired with WETH in the pool
    address public tokenA;

    /// @notice The single Uniswap V3 pool managed by this contract
    address public pool;

    /// @notice Canonical token0 / token1 ordering as stored in the pool
    address public token0;
    address public token1;

    struct Position {
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
    }

    /// @notice Tracks each user's most-recent minted position
    mapping(address => Position) public positions;

    // ─────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────

    event PoolCreated(address indexed pool, address token0, address token1, uint24 fee, uint160 sqrtPriceX96);
    event PositionMinted(
        address indexed user,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 amount0,
        uint256 amount1
    );
    event Refunded(address indexed user, uint256 ethRefund, uint256 tokenARefund);

    // ─────────────────────────────────────────────────────────────────────────
    // Callback data
    // ─────────────────────────────────────────────────────────────────────────

    struct MintCallbackData {
        address payer; // address whose tokens we pull (address(this) after deposit)
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Initializer
    // ─────────────────────────────────────────────────────────────────────────

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Initialises the proxy. Creates and initialises the Uniswap V3 pool.
     * @param _factory   UniswapV3Factory address
     * @param _weth      WETH9 address on this chain
     * @param _tokenA    The ERC-20 token to pair with WETH
     * @param _fee       Pool fee tier (e.g. 500, 3000, 10000)
     * @param _sqrtPriceX96  Initial sqrt price in Q64.96 format
     */
    function initialize(
        address _factory,
        address _weth,
        address _tokenA,
        uint24 _fee,
        uint160 _sqrtPriceX96
    ) external initializer {
        require(_factory != address(0), "PM: zero factory");
        require(_weth != address(0), "PM: zero weth");
        require(_tokenA != address(0), "PM: zero tokenA");
        require(_tokenA != _weth, "PM: tokenA == weth");
        require(_sqrtPriceX96 > 0, "PM: zero price");

        __Ownable_init(msg.sender);

        factory = _factory;
        weth = _weth;
        tokenA = _tokenA;

        // Create pool and store canonical ordering
        _createAndInitializePool(_tokenA, _fee, _sqrtPriceX96);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Internal pool creation
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @dev Creates and initialises the WETH/tokenA pool on Uniswap V3.
     *      Stores the pool address and the canonical token0/token1 ordering.
     */
    function _createAndInitializePool(
        address _tokenA,
        uint24 _fee,
        uint160 _sqrtPriceX96
    ) internal {
        address _weth = weth;

        // createPool requires tokenA != tokenB and returns address(0) if already exists
        address _pool = IUniswapV3Factory(factory).createPool(_weth, _tokenA, _fee);
        require(_pool != address(0), "PM: pool creation failed");

        // Initialize the price — reverts if already initialised
        IUniswapV3Pool(_pool).initialize(_sqrtPriceX96);

        pool = _pool;

        // Store canonical ordering (pool sorts by address)
        (token0, token1) = _weth < _tokenA ? (_weth, _tokenA) : (_tokenA, _weth);

        emit PoolCreated(_pool, token0, token1, _fee, _sqrtPriceX96);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Deposit & mint
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Deposit ETH + tokenA and mint a Uniswap V3 liquidity position.
     * @param tickLower      Lower tick of the desired price range
     * @param tickUpper      Upper tick of the desired price range
     * @param liquidity      Exact amount of liquidity to mint
     * @param amount0Max     Maximum amount of token0 willing to spend
     * @param amount1Max     Maximum amount of token1 willing to spend
     *
     * Caller must:
     *   - Send ETH equal to the maximum WETH amount they are willing to spend (amount0Max or amount1Max, depending on order)
     *   - Have approved this contract to spend `tokenA` up to the max amount.
     *
     * Any unused ETH or tokenA is refunded.
     */
    function deposit(
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 amount0Max,
        uint256 amount1Max
    ) external payable nonReentrant returns (uint256 amount0, uint256 amount1) {
        require(pool != address(0), "PM: pool not initialised");
        require(tickLower < tickUpper, "PM: tick order");
        require(liquidity > 0, "PM: zero liquidity");

        address _weth = weth;
        address _tokenA = tokenA;

        uint256 ethMax = (token0 == _weth) ? amount0Max : amount1Max;
        uint256 tokenAMax = (token0 == _weth) ? amount1Max : amount0Max;

        require(msg.value >= ethMax, "PM: insufficient ETH sent");

        // 1. Wrap ETH → WETH
        if (msg.value > 0) {
            IWETH9(_weth).deposit{value: msg.value}();
        }

        // 2. Pull maximum chosen tokenA from user into this contract
        TransferHelper.safeTransferFrom(_tokenA, msg.sender, address(this), tokenAMax);

        // 3. Pre-approve pool to pull tokens during callback
        TransferHelper.safeApprove(_weth, pool, amount0Max + amount1Max);
        TransferHelper.safeApprove(_tokenA, pool, amount0Max + amount1Max);

        // 4. Mint — triggers uniswapV3MintCallback where tokens are sent exactly
        bytes memory callbackData = abi.encode(MintCallbackData({payer: address(this)}));
        (amount0, amount1) = IUniswapV3Pool(pool).mint(
            address(this),
            tickLower,
            tickUpper,
            liquidity,
            callbackData
        );

        // 5. Check slippage constraints
        require(amount0 <= amount0Max, "PM: over amount0Max");
        require(amount1 <= amount1Max, "PM: over amount1Max");

        // 6. Revoke any leftover approval
        TransferHelper.safeApprove(_weth, pool, 0);
        TransferHelper.safeApprove(_tokenA, pool, 0);

        // 7. Store position
        positions[msg.sender] = Position({tickLower: tickLower, tickUpper: tickUpper, liquidity: liquidity});

        emit PositionMinted(msg.sender, tickLower, tickUpper, liquidity, amount0, amount1);

        // 8. Refund unused tokens (any unneeded weth unwrap + unused tokenA)
        _refund(msg.sender);
    }

    /**
     * @dev Refunds any unused WETH (unwrapped back to ETH) and tokenA to the user.
     */
    function _refund(address user) internal {
        address _weth = weth;
        address _tokenA = tokenA;

        uint256 wethBal = IWETH9(_weth).balanceOf(address(this));
        uint256 tokenABal;
        {
            (bool ok, bytes memory data) = _tokenA.staticcall(
                abi.encodeWithSignature("balanceOf(address)", address(this))
            );
            if (ok && data.length >= 32) tokenABal = abi.decode(data, (uint256));
        }

        uint256 ethRefund;
        uint256 tokenARefund;

        if (wethBal > 0) {
            IWETH9(_weth).withdraw(wethBal);
            ethRefund = wethBal;
            (bool sent, ) = user.call{value: ethRefund}("");
            require(sent, "PM: ETH refund failed");
        }

        if (tokenABal > 0) {
            tokenARefund = tokenABal;
            TransferHelper.safeTransfer(_tokenA, user, tokenARefund);
        }

        if (ethRefund > 0 || tokenARefund > 0) {
            emit Refunded(user, ethRefund, tokenARefund);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────
    // IUniswapV3MintCallback
    // ─────────────────────────────────────────────────────────────────────────

    /**
     * @notice Called by the pool during `mint()`. Transfers owed tokens from this contract to the pool.
     * @dev Only callable by the known pool address.
     */
    function uniswapV3MintCallback(
        uint256 amount0Owed,
        uint256 amount1Owed,
        bytes calldata data
    ) external override {
        require(msg.sender == pool, "PM: caller not pool");

        MintCallbackData memory decoded = abi.decode(data, (MintCallbackData));
        require(decoded.payer == address(this), "PM: invalid payer");

        if (amount0Owed > 0) {
            TransferHelper.safeTransfer(token0, msg.sender, amount0Owed);
        }
        if (amount1Owed > 0) {
            TransferHelper.safeTransfer(token1, msg.sender, amount1Owed);
        }
    }

    // ─────────────────────────────────────────────────────────────────────────
    // UUPS
    // ─────────────────────────────────────────────────────────────────────────

    /// @dev Only owner can upgrade the implementation.
    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}

    // ─────────────────────────────────────────────────────────────────────────
    // Receive ETH (for WETH unwrap refunds)
    // ─────────────────────────────────────────────────────────────────────────

    receive() external payable {}
}
