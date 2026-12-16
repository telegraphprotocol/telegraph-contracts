// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../facets/JobFacet.sol";
import "../interfaces/OnChainData.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice A job callback that keeps what it was told and who told it. Used
/// by tests/JobRequests.t.sol and scripts/mainnet/node-demo.sh jobs.
contract WeatherReceiver {
    address public immutable telegraph;
    uint256 public calls;
    uint256 public lastJobId;
    address public lastSender;
    string public lastCity;
    uint256 public lastValue;
    bool public lastOk;
    string public lastError;

    constructor(address diamond) {
        telegraph = diamond;
    }

    function subnetMessage(uint256 jobId, bool ok, OnChainData calldata answer, string calldata err) external {
        require(msg.sender == telegraph, "not telegraph");
        calls++;
        lastJobId = jobId;
        lastSender = msg.sender;
        lastOk = ok;
        lastError = err;
        if (answer.strings.length > 0) lastCity = answer.strings[0];
        if (answer.integers.length > 0) lastValue = answer.integers[0];
    }
}

/// @notice A dapp that asks inside its own function, whose arguments are
/// nothing like createJob's, and acts on the answer: a reading above the
/// threshold pays the policy out.
contract InsuranceDapp {
    bytes32 public constant WEATHER_CHECK = keccak256("WEATHER_CHECK");
    uint256 public constant THRESHOLD = 50;

    address public immutable telegraph;
    IERC20 public immutable usdc;
    mapping(uint256 => uint256) public policyOfJob;
    mapping(uint256 => bool) public answered;
    mapping(uint256 => bool) public paidOut;
    mapping(uint256 => uint256) public readingOf;
    mapping(uint256 => string) public cityOf;

    constructor(address diamond, address usdc_) {
        telegraph = diamond;
        usdc = IERC20(usdc_);
    }

    /// Lets the diamond take job prices from USDC the dapp already holds.
    function fund(uint256 amount) external {
        usdc.approve(telegraph, amount);
    }

    function _city(string memory city) internal pure returns (OnChainData memory p) {
        p.strings = new string[](1);
        p.strings[0] = city;
    }

    /// From the dapp's wallet (its allowance).
    function checkWeather(uint256 policyId, string calldata city) external returns (uint256 jobId) {
        jobId = JobFacet(telegraph).createJob(WEATHER_CHECK, _city(city), address(this));
        policyOfJob[jobId] = policyId;
    }

    /// Paid in the same call: the caller's USDC comes in and goes straight to
    /// the job; what the job did not cost goes back to the caller.
    function checkWeatherAndPay(uint256 policyId, string calldata city, uint256 maxPrice)
        external
        returns (uint256 jobId)
    {
        uint256 before = usdc.balanceOf(address(this));
        require(usdc.transferFrom(msg.sender, address(this), maxPrice), "pull failed");
        usdc.approve(telegraph, maxPrice);
        jobId = JobFacet(telegraph).createJobAndPay(WEATHER_CHECK, _city(city), address(this), maxPrice);
        usdc.approve(telegraph, 0);
        policyOfJob[jobId] = policyId;
        uint256 change = usdc.balanceOf(address(this)) - before;
        if (change > 0) require(usdc.transfer(msg.sender, change), "change failed");
    }

    /// Two independent requests from one transaction.
    function requestTwoCities(address callbackA, address callbackB) external returns (uint256 a, uint256 b) {
        a = JobFacet(telegraph).createJob(WEATHER_CHECK, _city("London"), callbackA);
        b = JobFacet(telegraph).createJob(WEATHER_CHECK, _city("Karachi"), callbackB);
    }

    function subnetMessage(uint256 jobId, bool, OnChainData calldata answer, string calldata) external {
        require(msg.sender == telegraph, "not telegraph");
        uint256 policyId = policyOfJob[jobId];
        answered[policyId] = true;
        if (answer.strings.length > 0) cityOf[policyId] = answer.strings[0];
        if (answer.integers.length > 0) {
            readingOf[policyId] = answer.integers[0];
            if (answer.integers[0] > THRESHOLD) paidOut[policyId] = true;
        }
    }
}
