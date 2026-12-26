// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../interfaces/ISubnetReceiverContract.sol";
import "../interfaces/OnChainData.sol";

/**
 * @title AllSubnetsCallbackContract
 * @notice Example callback contract that receives and verifies on-chain data from
 *         all Telegraph subnets with on_chain YAML layouts defined.
 *
 * Uses SOFT CHECKS ONLY — no reverts on unexpected data. Each subnet populates
 * its own storage slot and sets a status string. An error or incomplete response
 * sets a descriptive status without crashing the other subnets' results.
 *
 * ─── On-chain array layouts (per on_chain YAML) ────────────────────────────────
 *
 * Zeus (SN18) — Weather snapshot:
 *   integers[0] = temperature_celsius_x100  (e.g. 3075 = 30.75°C; int256 cast handles negatives)
 *   integers[1] = wind_speed_ms_x100        (e.g. 723 = 7.23 m/s)
 *   strings[0]  = forecast_time             (ISO8601 of selected hour)
 *   strings[1]  = location                  ("lat,lon")
 *   strings[2]  = model                     (e.g. "zeus")
 *
 * Bitmind (SN34) — detect-image:
 *   bools[0]    = is_ai_generated
 *   integers[0] = confidence_x10000         (e.g. 9029 = 0.9029)
 *
 * ItsAI (SN32) — text detection:
 *   bools[0]    = is_ai_text
 *   bools[1]    = status_ok
 *
 * Chutes (SN64) / Groq (SN101) / OpenAI (SN102) — LLM text:
 *   strings[0]  = response_text
 *   strings[1]  = model
 *   integers[0] = completion_tokens
 *   integers[1] = prompt_tokens
 */
contract AllSubnetsCallbackContract is ISubnetReceiverContract {
    address public immutable telegraph;

    constructor(address diamond) {
        telegraph = diamond;
    }

    // ── Request-to-subnet routing ────────────────────────────────────────────
    // The Diamond calls subnetMessage(requestId, ...) not subnetMessage(subnetId, ...).
    // Before creating the job (createJob), the caller registers its id here so
    // this contract can route by subnet ID.
    mapping(uint256 => uint256) public requestSubnet; // requestId → subnetId

    function registerRequest(uint256 requestId, uint256 subnetId) external {
        requestSubnet[requestId] = subnetId;
    }

    // ── Per-subnet status flags ──────────────────────────────────────────────
    // Keyed by subnetId, set by each handler. Never reverts.
    mapping(uint256 => string) public subnetStatus;

    // ── Zeus (SN18) ─────────────────────────────────────────────────────────
    int256  public zeusTemperatureX100;   // integers[0] cast to int256
    uint256 public zeusWindSpeedX100;     // integers[1]
    string  public zeusForecastTime;      // strings[0]
    string  public zeusLocation;          // strings[1]
    string  public zeusModel;             // strings[2]

    // ── Bitmind (SN34) ──────────────────────────────────────────────────────
    bool    public bitmindIsAI;           // bools[0]
    uint256 public bitmindConfidenceX10000; // integers[0]

    // ── ItsAI (SN32) ────────────────────────────────────────────────────────
    bool    public itsaiIsAIText;         // bools[0]
    bool    public itsaiStatusOk;         // bools[1]

    // ── LLM subnets (SN64, SN101, SN102) ────────────────────────────────────
    mapping(uint256 => string)  public llmResponseText;    // strings[0]
    mapping(uint256 => string)  public llmModel;           // strings[1]
    mapping(uint256 => uint256) public llmCompletionTokens; // integers[0]
    mapping(uint256 => uint256) public llmPromptTokens;     // integers[1]

    // ────────────────────────────────────────────────────────────────────────
    event SubnetDataReceived(uint256 indexed subnetId, bool success, string status);

    // ────────────────────────────────────────────────────────────────────────

    function subnetMessage(
        uint256 id,
        bool success,
        OnChainData calldata response,
        string calldata errorMessage
    ) external override {
        require(msg.sender == telegraph, "not telegraph");
        uint256 subnetId = requestSubnet[id];

        if (!success) {
            subnetStatus[subnetId] = string(abi.encodePacked("error: ", errorMessage));
            emit SubnetDataReceived(subnetId, false, subnetStatus[subnetId]);
            return;
        }

        if      (subnetId == 18)                           _handleZeus(response);
        else if (subnetId == 34)                           _handleBitmind(response);
        else if (subnetId == 32)                           _handleItsAI(response);
        else if (subnetId == 64 || subnetId == 101 || subnetId == 102) _handleLLM(subnetId, response);
        else    subnetStatus[subnetId] = "unhandled_subnet";

        emit SubnetDataReceived(subnetId, true, subnetStatus[subnetId]);
    }

    // ── Zeus handler ─────────────────────────────────────────────────────────
    // Soft check: requires at least integers[0] and strings[0] (forecast_time).
    // Sets weatherStatus based on temperature thresholds.
    function _handleZeus(OnChainData calldata r) internal {
        if (r.integers.length < 2 || r.strings.length < 1 || bytes(r.strings[0]).length == 0) {
            subnetStatus[18] = "data_incomplete";
            return;
        }

        zeusTemperatureX100 = int256(r.integers[0]);
        zeusWindSpeedX100   = r.integers[1];
        zeusForecastTime    = r.strings[0];
        zeusLocation        = r.strings.length >= 2 ? r.strings[1] : "";
        zeusModel           = r.strings.length >= 3 ? r.strings[2] : "";

        // Conditional logic: thresholds in Celsius × 100
        // extreme_heat  > 40°C  (4000)
        // freezing      < 0°C   (0, using int256 sign)
        // normal        otherwise
        if      (zeusTemperatureX100 > 4000) subnetStatus[18] = "extreme_heat";
        else if (zeusTemperatureX100 < 0)    subnetStatus[18] = "freezing";
        else                                  subnetStatus[18] = "normal";
    }

    // ── Bitmind handler ──────────────────────────────────────────────────────
    function _handleBitmind(OnChainData calldata r) internal {
        if (r.bools.length < 1 || r.integers.length < 1) {
            subnetStatus[34] = "data_incomplete";
            return;
        }
        bitmindIsAI             = r.bools[0];
        bitmindConfidenceX10000 = r.integers[0];
        subnetStatus[34] = bitmindIsAI ? "ai_detected" : "authentic";
    }

    // ── ItsAI handler ────────────────────────────────────────────────────────
    function _handleItsAI(OnChainData calldata r) internal {
        if (r.bools.length < 1) {
            subnetStatus[32] = "data_incomplete";
            return;
        }
        itsaiIsAIText = r.bools[0];
        itsaiStatusOk = r.bools.length >= 2 ? r.bools[1] : false;
        subnetStatus[32] = itsaiIsAIText ? "ai_text" : "human_text";
    }

    // ── LLM handler (Chutes / Groq / OpenAI) ────────────────────────────────
    function _handleLLM(uint256 id, OnChainData calldata r) internal {
        if (r.strings.length < 1 || bytes(r.strings[0]).length == 0) {
            subnetStatus[id] = "data_incomplete";
            return;
        }
        llmResponseText[id]     = r.strings[0];
        llmModel[id]            = r.strings.length >= 2 ? r.strings[1] : "";
        llmCompletionTokens[id] = r.integers.length >= 1 ? r.integers[0] : 0;
        llmPromptTokens[id]     = r.integers.length >= 2 ? r.integers[1] : 0;
        subnetStatus[id]        = "response_received";
    }

    // ── View helpers ─────────────────────────────────────────────────────────

    function getZeusTemperatureCelsius() external view returns (int256) {
        return zeusTemperatureX100 / 100;
    }

    function getBitmindConfidence() external view returns (uint256) {
        return bitmindConfidenceX10000 / 100; // returns as percentage × 100 (e.g. 9029 → 90)
    }

    function getAllStatuses() external view returns (
        string memory zeus,
        string memory bitmind,
        string memory itsai,
        string memory chutes,
        string memory groq,
        string memory openai
    ) {
        return (
            subnetStatus[18],
            subnetStatus[34],
            subnetStatus[32],
            subnetStatus[64],
            subnetStatus[101],
            subnetStatus[102]
        );
    }
}
