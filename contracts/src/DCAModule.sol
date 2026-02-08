// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title DCAModule — Automated dollar-cost averaging orders
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface ISwapRouter {
    function swap(address tokenIn, address tokenOut, uint256 amountIn) external returns (uint256 amountOut);
}

contract DCAModule {
    struct Order {
        address owner;
        address tokenIn;
        address tokenOut;
        uint256 amountPerExecution;
        uint256 interval;        // seconds between executions
        uint256 totalExecutions; // 0 = unlimited
        uint256 executionCount;
        uint256 lastExecuted;
        bool active;
    }

    ISwapRouter public router;
    address public admin;
    uint256 public orderCount;
    mapping(uint256 => Order) public orders;
    uint256 public protocolFeeBps; // max 100 = 1%

    event OrderCreated(uint256 indexed id, address indexed owner, address tokenIn, address tokenOut, uint256 amount, uint256 interval);
    event OrderExecuted(uint256 indexed id, uint256 amountIn, uint256 amountOut);
    event OrderCancelled(uint256 indexed id);
    event OrderPaused(uint256 indexed id, bool paused);

    modifier onlyAdmin() { require(msg.sender == admin, "not admin"); _; }

    constructor(address _router, uint256 _feeBps) {
        require(_router != address(0), "zero router");
        require(_feeBps <= 100, "fee too high");
        router = ISwapRouter(_router);
        admin = msg.sender;
        protocolFeeBps = _feeBps;
    }

    function createOrder(
        address _tokenIn, address _tokenOut, uint256 _amount,
        uint256 _interval, uint256 _totalExecutions
    ) external returns (uint256 id) {
        require(_tokenIn != address(0) && _tokenOut != address(0), "zero token");
        require(_tokenIn != _tokenOut, "same token");
        require(_amount > 0, "zero amount");
        require(_interval >= 1 hours, "too frequent");

        id = orderCount++;
        orders[id] = Order(
            msg.sender, _tokenIn, _tokenOut, _amount,
            _interval, _totalExecutions, 0, 0, true
        );

        emit OrderCreated(id, msg.sender, _tokenIn, _tokenOut, _amount, _interval);
    }

    function execute(uint256 _id) external {
        Order storage o = orders[_id];
        require(o.active, "not active");
        require(block.timestamp >= o.lastExecuted + o.interval, "too early");
        if (o.totalExecutions > 0) {
            require(o.executionCount < o.totalExecutions, "completed");
        }

        o.lastExecuted = block.timestamp;
        o.executionCount++;

        // Auto-deactivate if completed
        if (o.totalExecutions > 0 && o.executionCount >= o.totalExecutions) {
            o.active = false;
        }

        uint256 amount = o.amountPerExecution;
        uint256 fee = (amount * protocolFeeBps) / 10000;
        uint256 swapAmount = amount - fee;

        require(IERC20(o.tokenIn).transferFrom(o.owner, address(this), amount), "transfer failed");
        if (fee > 0) {
            require(IERC20(o.tokenIn).transfer(admin, fee), "fee transfer failed");
        }

        IERC20(o.tokenIn).transfer(address(router), swapAmount);
        uint256 amountOut = router.swap(o.tokenIn, o.tokenOut, swapAmount);
        require(amountOut > 0, "swap failed");

        require(IERC20(o.tokenOut).transfer(o.owner, amountOut), "out transfer failed");

        emit OrderExecuted(_id, amount, amountOut);
    }

    function cancelOrder(uint256 _id) external {
        Order storage o = orders[_id];
        require(o.owner == msg.sender, "not owner");
        require(o.active, "not active");
        o.active = false;
        emit OrderCancelled(_id);
    }

    function pauseOrder(uint256 _id, bool _pause) external {
        Order storage o = orders[_id];
        require(o.owner == msg.sender, "not owner");
        if (_pause) {
            require(o.active, "not active");
            o.active = false;
        } else {
            require(!o.active, "already active");
            if (o.totalExecutions > 0) require(o.executionCount < o.totalExecutions, "completed");
            o.active = true;
        }
        emit OrderPaused(_id, _pause);
    }

    function canExecute(uint256 _id) external view returns (bool) {
        Order storage o = orders[_id];
        if (!o.active) return false;
        if (block.timestamp < o.lastExecuted + o.interval) return false;
        if (o.totalExecutions > 0 && o.executionCount >= o.totalExecutions) return false;
        return true;
    }

    function setFee(uint256 _feeBps) external onlyAdmin {
        require(_feeBps <= 100, "fee too high");
        protocolFeeBps = _feeBps;
    }
}
