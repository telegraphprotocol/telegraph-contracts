// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibIntentCatalog
/// @notice Prefixes, intent specs and intent proposals.
///
/// A PREFIX (FX_NOW) is not an intent: no miner registers for it and it is
/// never ranked. It names a family and carries the family's kind, and the
/// family's scoring module (adapter or comparator) is registered on it. Every
/// intent (FX_NOW_EUR) must extend a registered prefix with "_" and takes the
/// kind of its LONGEST registered prefix, the same longest-prefix rule the node
/// uses to pick the module (pkg/scoring/family).
///
/// A deterministic or hybrid intent carries a SPEC: how its miners are asked
/// and compared. Nodes copy it into their intent_specs table from events, so
/// every validator scores against the same values. A judgment intent has none.
///
/// Anyone may PROPOSE an intent (with a small bond); the admin approves it
/// (optionally editing it) or rejects it. Only approved intents become
/// canonical, so a node never sees a pending or rejected one.
///
/// Own diamond storage slot. Append-only once deployed.
///
/// checkIntent and fingerprint are linked (delegatecall), not inlined: copied
/// into each caller they put LibIntentSpecOps and IntentCatalogFacet over the
/// EIP-7825 deploy limit under Glamsterdam pricing.
library LibIntentCatalog {
    bytes32 internal constant POSITION = keccak256("telegraph.intentcatalog.v1");

    /// Kinds. 0 is "none" (no prefix). Values are what the node maps to its
    /// class names, so they never change.
    uint8 internal constant KIND_DETERMINISTIC = 1;
    uint8 internal constant KIND_HYBRID = 2;
    uint8 internal constant KIND_JUDGMENT = 3;

    /// Comparator codes (0 Exact, 1 AbsTol, 2 RelTol, 3 PassFail), as in the
    /// comparator WASM's spec buffer.
    uint8 internal constant CMP_ABS_TOL = 1;
    uint8 internal constant CMP_REL_TOL = 2;
    uint8 internal constant CMP_PASS_FAIL = 3;

    /// One intent's scoring spec: the intent_specs row, minus what the node
    /// fills itself. The JSON fields are checked by the node, not here.
    struct Spec {
        uint8 comparatorCode;
        uint32 toleranceBps;
        uint64 scale; // fixed-point multiplier applied to a parsed value
        string[] questionKeys; // the fixed questions, asked of every miner
        string questionTemplate; // "{key}" is replaced by each question key
        string label;
        string fusion; // JSON, hybrid only
        string responseFormat; // JSON, optional
        string truthParams; // JSON, optional ("{}" when empty)
    }

    struct Prefix {
        uint8 kind; // 0: not a prefix
        uint256 index; // position in prefixList
    }

    struct Proposal {
        address proposer; // zero: no pending proposal
        uint256 bond; // USDC held for it
        string description;
        Spec spec;
    }

    struct Layout {
        mapping(bytes32 => Prefix) prefixes;
        string[] prefixList;
        /// Approved intents' specs (empty for judgment intents).
        mapping(bytes32 => Spec) specs;
        mapping(bytes32 => Proposal) proposals;
        /// The proposal bond in USD (6 decimals), paid in USDC. 0: none.
        uint64 proposalUsd;
        /// Keep a rejected proposal's bond instead of returning it: it is
        /// added to the protocol fees, paid by claimProtocolFees().
        bool keepBondOnReject;
        /// An intent's own kind (setIntentKinds); 0: its longest prefix's.
        mapping(bytes32 => uint8) intentKinds;
        /// The bond in USD (6 decimals), paid in USDC, for registerIntent
        /// (no approval step). Its own setting, apart from proposalUsd. 0: none.
        uint64 registerIntentUsd;
        /// Who registered an intent through registerIntent, and the USDC
        /// held for it until the intent is removed. Zero for admin-added ones.
        mapping(bytes32 => address) creator;
        mapping(bytes32 => uint256) creatorBond;
        /// Fingerprint (see fingerprint) -> the intent id that holds it, and
        /// the reverse. registerIntent refuses a fingerprint already held, so
        /// the same question under a new name cannot be registered twice.
        mapping(bytes32 => bytes32) specOwner;
        mapping(bytes32 => bytes32) specOf;
        /// When registerIntent created the intent: the creator may retire it
        /// for RETIRE_WINDOW after that (retireIntent).
        mapping(bytes32 => uint64) createdAt;
        /// The intent's current version. 0 on an intent that predates versions
        /// (read it with versionOf: that is version 1). A change to an existing
        /// intent's description or spec starts the next version and archives the
        /// one it replaces, so no version is ever mutated in place and an old
        /// one stays readable (specAt, descriptionAt).
        mapping(bytes32 => uint32) version;
        mapping(bytes32 => mapping(uint32 => Spec)) specAt;
        mapping(bytes32 => mapping(uint32 => string)) descriptionAt;
        /// Set by the admin (suspendIntent): nodes stop routing new requests to
        /// the intent while its rankings and history stay. resumeIntent clears it.
        mapping(bytes32 => bool) suspended;
        /// Set by the admin (approveBootstrapEvaluator): the intent counts as
        /// having an evaluation path until a real adapter is registered on its
        /// family. Nodes score it with their default evaluator meanwhile.
        mapping(bytes32 => bool) bootstrapEvaluator;
        /// How many canonical intents extend each prefix key, so the prefix
        /// checks need no scan of the list (GHSA-j9v3); counted: in those counts.
        mapping(bytes32 => uint256) intentsUnder;
        mapping(bytes32 => bool) counted;
    }

    /// The version of an intent that exists: 1 when it predates versions.
    function versionOf(Layout storage l, bytes32 key) internal view returns (uint32 v) {
        v = l.version[key];
        if (v == 0) v = 1;
    }

    /// How long a creator can retire their own intent. After it, only the
    /// admin removes one: miners may by then serve it.
    uint64 internal constant RETIRE_WINDOW = 7 days;

    function layout() internal pure returns (Layout storage l) {
        bytes32 slot = POSITION;
        assembly {
            l.slot := slot
        }
    }

    function isPrefix(bytes32 key) internal view returns (bool) {
        return layout().prefixes[key].kind != 0;
    }

    /// `intent`'s own kind if set, else its longest registered "_"-prefix's,
    /// 0 for none. The walk is from the full name down, so the first hit is the longest.
    /// A trailing "_" is skipped: a prefix needs a non-empty suffix, as in extends.
    function kindOf(string calldata intent) internal view returns (uint8) {
        bytes calldata b = bytes(intent);
        Layout storage l = layout();
        uint8 own = l.intentKinds[keccak256(b)];
        if (own != 0) return own;
        for (uint256 i = b.length; i > 1; i--) {
            if (i < b.length && b[i - 1] == "_") {
                uint8 k = l.prefixes[keccak256(b[:i - 1])].kind;
                if (k != 0) return k;
            }
        }
        return 0;
    }

    /// Adds `intent` to (up) or takes it from intentsUnder of every prefix it
    /// extends, once either way. Same boundary as extends.
    function countUnder(string memory intent, bool up) internal {
        Layout storage l = layout();
        bytes32 key = keccak256(bytes(intent));
        if (l.counted[key] == up) return;
        l.counted[key] = up;
        bytes memory b = bytes(intent);
        for (uint256 i = 0; i + 1 < b.length; i++) {
            if (b[i] != "_") continue;
            bytes32 k;
            assembly {
                k := keccak256(add(b, 32), i)
            }
            if (up) l.intentsUnder[k]++;
            else l.intentsUnder[k]--;
        }
    }

    /// True when `prefix` + "_" starts `intent`.
    function extends(string memory intent, string memory prefix) internal pure returns (bool) {
        bytes memory a = bytes(intent);
        bytes memory p = bytes(prefix);
        if (a.length <= p.length + 1 || a[p.length] != "_") return false;
        for (uint256 i = 0; i < p.length; i++) {
            if (a[i] != p[i]) return false;
        }
        return true;
    }

    /// Reverts unless `intent` may be added with this description and spec.
    function checkIntent(string calldata intent, string calldata description, Spec calldata spec) external view {
        require(bytes(intent).length > 0, "MinerRegistryFacet: empty intent");
        require(bytes(intent).length <= 64, "IntentCatalog: name over 64 bytes");
        for (uint256 i = 0; i < bytes(intent).length; i++) {
            bytes1 c = bytes(intent)[i];
            require((c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || c == "_", "IntentCatalog: name is not A-Z 0-9 _");
        }
        // A description is required (audit 2026-08-06): the router classifies
        // prompts against it, so an intent without one is canonical but
        // unroutable.
        require(bytes(description).length > 0, "MinerRegistryFacet: empty description");
        require(!isPrefix(keccak256(bytes(intent))), "IntentCatalog: name is a prefix");
        uint8 kind = kindOf(intent);
        require(kind != 0, "IntentCatalog: no registered prefix");
        checkSpec(kind, spec);
    }

    /// Reverts unless `spec` fits an intent of `kind`. Basic checks only; the
    /// node validates the JSON fields and skips (and logs) a spec it rejects.
    function checkSpec(uint8 kind, Spec calldata spec) internal pure {
        if (kind == KIND_JUDGMENT) {
            require(
                spec.questionKeys.length == 0 && bytes(spec.questionTemplate).length == 0
                    && bytes(spec.fusion).length == 0 && spec.scale == 0,
                "IntentCatalog: a judgment intent takes no spec"
            );
            return;
        }
        require(spec.comparatorCode <= CMP_PASS_FAIL, "IntentCatalog: bad comparator");
        if (spec.comparatorCode == CMP_ABS_TOL || spec.comparatorCode == CMP_REL_TOL) {
            require(spec.toleranceBps > 0, "IntentCatalog: zero tolerance");
        }
        require(spec.scale > 0, "IntentCatalog: zero scale");
        require(spec.questionKeys.length > 0, "IntentCatalog: no question keys");
        for (uint256 i = 0; i < spec.questionKeys.length; i++) {
            require(bytes(spec.questionKeys[i]).length > 0, "IntentCatalog: empty question key");
        }
        require(bytes(spec.questionTemplate).length > 0, "IntentCatalog: empty question template");
        if (kind == KIND_HYBRID) {
            require(bytes(spec.fusion).length > 0, "IntentCatalog: a hybrid intent needs fusion");
        } else {
            require(bytes(spec.fusion).length == 0, "IntentCatalog: fusion is for hybrid intents");
        }
    }

    /// What makes two intents the same question, whatever they are called. A
    /// deterministic or hybrid intent: the comparator, tolerance, scale, the
    /// SET of question keys (order does not matter), the template, fusion and
    /// the response format and truth params. The name, label and description
    /// are left out, so a different city (a different key) is a different
    /// intent, and the same keys, template and format are the same one. A
    /// judgment intent has no spec: its description text stands in. Text is
    /// compared with extra whitespace collapsed, and keys, template and
    /// description also without case, so `Dubai`, ` dubai ` and `DUBAI` match.
    function fingerprint(uint8 kind, string memory description, Spec memory spec) external pure returns (bytes32) {
        if (kind == KIND_JUDGMENT) return keccak256(abi.encode("judgment", _norm(bytes(description), true)));
        uint256 n = spec.questionKeys.length;
        bytes32[] memory h = new bytes32[](n);
        uint256 m;
        for (uint256 i = 0; i < n; i++) {
            bytes32 v = _norm(bytes(spec.questionKeys[i]), true);
            uint256 j = m;
            while (j > 0 && h[j - 1] > v) j--;
            if (j > 0 && h[j - 1] == v) continue; // a set: a repeated key counts once
            for (uint256 k = m; k > j; k--) h[k] = h[k - 1];
            h[j] = v;
            m++;
        }
        assembly {
            mstore(h, m)
        }
        return keccak256(
            abi.encode(
                spec.comparatorCode,
                spec.toleranceBps,
                spec.scale,
                keccak256(abi.encodePacked(h)),
                _norm(bytes(spec.questionTemplate), true),
                _norm(bytes(spec.fusion), false),
                _norm(bytes(spec.responseFormat), false),
                _norm(bytes(spec.truthParams), false)
            )
        );
    }

    /// keccak256 of `b` with runs of space, tab and line breaks collapsed to
    /// one space and the ends trimmed, and ASCII letters lowercased if `lower`.
    function _norm(bytes memory b, bool lower) private pure returns (bytes32) {
        bytes memory out = new bytes(b.length);
        uint256 n;
        bool gap;
        for (uint256 i = 0; i < b.length; i++) {
            bytes1 c = b[i];
            if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
                gap = n > 0;
                continue;
            }
            if (gap) {
                out[n++] = 0x20;
                gap = false;
            }
            if (lower && c >= 0x41 && c <= 0x5a) c = bytes1(uint8(c) + 32);
            out[n++] = c;
        }
        assembly ("memory-safe") {
            mstore(out, n)
        }
        return keccak256(out);
    }

    /// Copies `spec` into storage field by field (a calldata struct with a
    /// string[] cannot be assigned to storage in one go).
    function store(Spec storage s, Spec calldata spec) internal {
        s.comparatorCode = spec.comparatorCode;
        s.toleranceBps = spec.toleranceBps;
        s.scale = spec.scale;
        delete s.questionKeys;
        for (uint256 i = 0; i < spec.questionKeys.length; i++) {
            s.questionKeys.push(spec.questionKeys[i]);
        }
        s.questionTemplate = spec.questionTemplate;
        s.label = spec.label;
        s.fusion = spec.fusion;
        s.responseFormat = spec.responseFormat;
        s.truthParams = spec.truthParams;
    }
}
