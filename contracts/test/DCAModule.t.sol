// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/DCAModule.sol";

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transfer(address to, uint256 a) external returns (bool) {
        require(balanceOf[msg.sender] >= a); balanceOf[msg.sender] -= a; balanceOf[to] += a; return true;
    }
    function transferFrom(address f, address t, uint256 a) external returns (bool) {
        require(balanceOf[f] >= a && allowance[f][msg.sender] >= a);
        allowance[f][msg.sender] -= a; balanceOf[f] -= a; balanceOf[t] += a; return true;
    }
}

contract MockRouter {
    MockToken public tokenOut;
    constructor(address _out) { tokenOut = MockToken(_out); }
    function swap(address, address, uint256 amountIn) external returns (uint256) {
        uint256 out = amountIn; // 1:1 for testing
        tokenOut.mint(msg.sender, out);
        return out;
    }
}

contract DCAModuleTest is Test {
    DCAModule dca;
    MockToken usdc;
    MockToken weth;
    MockRouter router;
    address alice = makeAddr("alice");
    address keeper = makeAddr("keeper");

    function setUp() public {
        usdc = new MockToken();
        weth = new MockToken();
        router = new MockRouter(address(weth));
        dca = new DCAModule(address(router), 50); // 0.5% fee

        usdc.mint(alice, 100_000e18);
        vm.prank(alice);
        usdc.approve(address(dca), type(uint256).max);
    }

    // ─── Constructor ─────────────────────────────────────────────────
    function test_constructor() public view {
        assertEq(dca.protocolFeeBps(), 50);
    }

    function test_constructor_zeroRouter() public {
        vm.expectRevert(bytes("zero router"));
        new DCAModule(address(0), 0);
    }

    function test_constructor_feeTooHigh() public {
        vm.expectRevert(bytes("fee too high"));
        new DCAModule(address(router), 101);
    }

    // ─── Create Order ────────────────────────────────────────────────
    function test_createOrder() public {
        vm.prank(alice);
        uint256 id = dca.createOrder(address(usdc), address(weth), 100e18, 1 days, 10);
        assertEq(id, 0);
        assertEq(dca.orderCount(), 1);
    }

    function test_createOrder_zeroToken() public {
        vm.prank(alice);
        vm.expectRevert(bytes("zero token"));
        dca.createOrder(address(0), address(weth), 100e18, 1 days, 10);
    }

    function test_createOrder_sameToken() public {
        vm.prank(alice);
        vm.expectRevert(bytes("same token"));
        dca.createOrder(address(usdc), address(usdc), 100e18, 1 days, 10);
    }

    function test_createOrder_zeroAmount() public {
        vm.prank(alice);
        vm.expectRevert(bytes("zero amount"));
        dca.createOrder(address(usdc), address(weth), 0, 1 days, 10);
    }

    function test_createOrder_tooFrequent() public {
        vm.prank(alice);
        vm.expectRevert(bytes("too frequent"));
        dca.createOrder(address(usdc), address(weth), 100e18, 30 minutes, 10);
    }

    // ─── Execute ─────────────────────────────────────────────────────
    function test_execute() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 0);

        vm.warp(block.timestamp + 1 hours);
        vm.prank(keeper);
        dca.execute(0);

        assertEq(weth.balanceOf(alice), 99.5e18); // 100 - 0.5% fee = 99.5
    }

    function test_execute_tooEarly() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 days, 0);
        vm.prank(keeper);
        vm.expectRevert(bytes("too early"));
        dca.execute(0);
    }

    function test_execute_notActive() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 0);
        vm.prank(alice);
        dca.cancelOrder(0);
        vm.warp(block.timestamp + 1 hours);
        vm.prank(keeper);
        vm.expectRevert(bytes("not active"));
        dca.execute(0);
    }

    function test_execute_completed() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 1);
        vm.warp(block.timestamp + 1 hours);
        dca.execute(0);
        // Now completed
        vm.warp(block.timestamp + 1 hours);
        vm.expectRevert(bytes("not active"));
        dca.execute(0);
    }

    function test_execute_multiple() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 3);
        for (uint256 i; i < 3; i++) {
            vm.warp(block.timestamp + 1 hours);
            dca.execute(0);
        }
        assertEq(weth.balanceOf(alice), 298.5e18); // 3 * 99.5
    }

    // ─── Cancel ──────────────────────────────────────────────────────
    function test_cancelOrder() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 0);
        vm.prank(alice);
        dca.cancelOrder(0);
    }

    function test_cancel_notOwner() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 0);
        vm.prank(keeper);
        vm.expectRevert(bytes("not owner"));
        dca.cancelOrder(0);
    }

    // ─── Pause/Resume ────────────────────────────────────────────────
    function test_pauseOrder() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 0);
        vm.prank(alice);
        dca.pauseOrder(0, true);
        assertFalse(dca.canExecute(0));
        vm.prank(alice);
        dca.pauseOrder(0, false);
    }

    function test_pause_notOwner() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 0);
        vm.prank(keeper);
        vm.expectRevert(bytes("not owner"));
        dca.pauseOrder(0, true);
    }

    // ─── Views ───────────────────────────────────────────────────────
    function test_canExecute_fresh() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 0);
        // lastExecuted = 0, so timestamp >= 0 + interval → depends on block.timestamp
        // block.timestamp is 1 by default, so 1 >= 0 + 3600 = false
        assertFalse(dca.canExecute(0));
    }

    function test_canExecute_ready() public {
        vm.prank(alice);
        dca.createOrder(address(usdc), address(weth), 100e18, 1 hours, 0);
        vm.warp(block.timestamp + 1 hours);
        assertTrue(dca.canExecute(0));
    }

    // ─── Admin ───────────────────────────────────────────────────────
    function test_setFee() public {
        dca.setFee(25);
        assertEq(dca.protocolFeeBps(), 25);
    }

    function test_setFee_tooHigh() public {
        vm.expectRevert(bytes("fee too high"));
        dca.setFee(101);
    }
}
