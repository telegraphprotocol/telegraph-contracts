// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/**
 * @title SubnetCallback
 * @notice Deploy on the SAME chain as the Diamond (e.g. Sepolia or Fuji).
 *        Use this contract's address as the callback when calling the Diamond's
 *        createJob() / createJobAndPay(). The Diamond calls subnetMessage()
 *        when the job resolves.
 *
 * Response layout (read from explorer via view functions):
 * - Zeus (subnet 18, "predict"): strings[0]=variable data, [1]=variable unit, [2]=time data, [3]=time unit, [4]=gridLat, [5]=gridLon
 * - Bitmind detect-image: strings[0]=confidence, bools[0]=isAI
 * - Bitmind detect-video: strings[0]=confidence, [1]=summary, [2]=verdict, [3]=browserUrl, [4]=processedUrl; bools[0]=isAI
 *
 * Testnet Diamond (Sepolia): 0x95DAB2159770d2877493Bd13A25BBf2701e989fE
 * Testnet Diamond (Fuji):    0xFB06c12A6FB8f057D6cbEA5817A3D2C0649040A2
 */

struct OnChainData {
    address[] addresses;
    uint256[] integers;
    string[] strings;
    bool[] bools;
}

contract SubnetCallback {
    uint256 public lastId;
    bool public lastSuccess;
    string public lastErrorMessage;
    uint256 public callCount;

    address[] public lastAddresses;
    uint256[] public lastIntegers;
    string[] public lastStrings;
    bool[] public lastBools;

    event SubnetMessageReceived(uint256 indexed id, bool success, string errorMessage);

    /// @notice Called by the Telegraph Diamond (transitionToTerminal) when the job resolves.
    function subnetMessage(
        uint256 id,
        bool success,
        OnChainData calldata response,
        string calldata errorMessage
    ) external {
        lastId = id;
        lastSuccess = success;
        lastErrorMessage = errorMessage;
        callCount++;

        delete lastAddresses;
        for (uint256 i = 0; i < response.addresses.length; i++) lastAddresses.push(response.addresses[i]);
        delete lastIntegers;
        for (uint256 i = 0; i < response.integers.length; i++) lastIntegers.push(response.integers[i]);
        delete lastStrings;
        for (uint256 i = 0; i < response.strings.length; i++) lastStrings.push(response.strings[i]);
        delete lastBools;
        for (uint256 i = 0; i < response.bools.length; i++) lastBools.push(response.bools[i]);

        emit SubnetMessageReceived(id, success, errorMessage);
    }

    // ---------- Generic view (explorer-friendly) ----------

    /// @notice Summary of last response: id, success, errorMessage, callCount, first two string results.
    function getLastResponseSummary()
        external
        view
        returns (
            uint256 id,
            bool success,
            string memory errorMessage,
            uint256 count,
            string memory primaryResult,
            string memory secondaryResult
        )
    {
        return (
            lastId,
            lastSuccess,
            lastErrorMessage,
            callCount,
            lastStrings.length > 0 ? lastStrings[0] : "",
            lastStrings.length > 1 ? lastStrings[1] : ""
        );
    }

    /// @notice Get last response string by index (0-based). Returns "" if index out of range.
    function getLastString(uint256 index) external view returns (string memory) {
        return index < lastStrings.length ? lastStrings[index] : "";
    }

    /// @notice Get last response integer by index (0-based). Returns 0 if index out of range.
    function getLastInteger(uint256 index) external view returns (uint256) {
        return index < lastIntegers.length ? lastIntegers[index] : 0;
    }

    /// @notice Get last response bool by index (0-based). Returns false if index out of range.
    function getLastBool(uint256 index) external view returns (bool) {
        return index < lastBools.length ? lastBools[index] : false;
    }

    /// @notice Number of strings / integers / bools in last response (for explorer iteration).
    function getLastResponseLengths() external view returns (uint256 numStrings, uint256 numIntegers, uint256 numBools) {
        return (lastStrings.length, lastIntegers.length, lastBools.length);
    }

    // ---------- Zeus (subnet 18) — weather predict ----------

    /// @notice Zeus: variable data (comma-separated values).
    function getZeusVariableData() external view returns (string memory) {
        return lastStrings.length > 0 ? lastStrings[0] : "";
    }

    /// @notice Zeus: variable unit (e.g. "mm", "°C").
    function getZeusVariableUnit() external view returns (string memory) {
        return lastStrings.length > 1 ? lastStrings[1] : "";
    }

    /// @notice Zeus: time data (comma-separated timestamps).
    function getZeusTimeData() external view returns (string memory) {
        return lastStrings.length > 2 ? lastStrings[2] : "";
    }

    /// @notice Zeus: time unit.
    function getZeusTimeUnit() external view returns (string memory) {
        return lastStrings.length > 3 ? lastStrings[3] : "";
    }

    /// @notice Zeus: grid latitude.
    function getZeusGridLat() external view returns (string memory) {
        return lastStrings.length > 4 ? lastStrings[4] : "";
    }

    /// @notice Zeus: grid longitude.
    function getZeusGridLon() external view returns (string memory) {
        return lastStrings.length > 5 ? lastStrings[5] : "";
    }

    // ---------- Bitmind (subnet 34) — detect-image / detect-video ----------

    /// @notice Bitmind: isAI (detect-image / detect-video).
    function getBitmindIsAI() external view returns (bool) {
        return lastBools.length > 0 && lastBools[0];
    }

    /// @notice Bitmind: confidence (detect-image / detect-video), strings[0].
    function getBitmindConfidence() external view returns (string memory) {
        return lastStrings.length > 0 ? lastStrings[0] : "";
    }

    /// @notice Bitmind detect-video: absurdity summary, strings[1].
    function getBitmindSummary() external view returns (string memory) {
        return lastStrings.length > 1 ? lastStrings[1] : "";
    }

    /// @notice Bitmind detect-video: absurdity verdict, strings[2].
    function getBitmindVerdict() external view returns (string memory) {
        return lastStrings.length > 2 ? lastStrings[2] : "";
    }

    /// @notice Bitmind detect-video: browser-compatible URL, strings[3].
    function getBitmindBrowserUrl() external view returns (string memory) {
        return lastStrings.length > 3 ? lastStrings[3] : "";
    }

    /// @notice Bitmind detect-video: processed video URL, strings[4].
    function getBitmindProcessedVideoUrl() external view returns (string memory) {
        return lastStrings.length > 4 ? lastStrings[4] : "";
    }
}
