// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/core/DiamondLoupeFacet.sol";
import "../evm/facets/core/DiamondProxyInit.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../script/SetDiamondProxyAbi.s.sol";
import "../script/DeployProd.s.sol";

/// A diamond as SetDiamondProxyAbi sees it: facets() lists these selectors, diamondCut runs the init.
contract LoupeMock {
    address public owner = msg.sender;
    bytes4[] internal sels;

    constructor(bytes4[] memory s) {
        sels = s;
    }

    function facets() external view returns (IDiamondLoupe.Facet[] memory f) {
        f = new IDiamondLoupe.Facet[](1);
        f[0] = IDiamondLoupe.Facet(address(this), sels);
    }

    function diamondCut(IDiamondCut.FacetCut[] calldata, address init, bytes calldata data) external {
        (bool ok,) = init.delegatecall(data);
        require(ok, "init failed");
    }
}

contract StubDeployHarness is DeployProd {
    function deploy() external returns (address) {
        bytes memory init = abi.encodeWithSelector(
            AdminFacet.initializeDiamond.selector, "Base", 8453, "Telegraph", "MSG", address(0), 0
        );
        address d = _deployDiamond(_deployFacetsAndBuildCuts(), address(this), init);
        // DeployProd.run adds PricingFacet in its own cut.
        IDiamondCut.FacetCut[] memory cut = new IDiamondCut.FacetCut[](1);
        cut[0] = _toCut(address(new PricingFacet()), getPricingSelectors());
        IDiamondCut(d).diamondCut(cut, address(0), "");
        return d;
    }
}

/// DiamondABI (the Etherscan proxy stub) against the committed live selector list, and DiamondProxyInit.
contract DiamondABITest is Test {
    event Upgraded(address indexed implementation);

    string internal constant LIST = "tests/fixtures/diamond-selectors.txt";
    string internal constant ARTIFACT = "out/DiamondABI.sol/DiamondABI.json";

    address internal stub;
    address internal diamond;
    DiamondProxyInit internal proxyInit;

    function setUp() public {
        stub = deployCode("DiamondABI.sol:DiamondABI");
        proxyInit = new DiamondProxyInit();
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](2);
        bytes4[] memory l = new bytes4[](2);
        (l[0], l[1]) = (DiamondLoupeFacet.facets.selector, DiamondLoupeFacet.facetAddress.selector);
        cuts[0] = IDiamondCut.FacetCut(address(new DiamondLoupeFacet()), IDiamondCut.FacetCutAction.Add, l);
        bytes4[] memory a = new bytes4[](2);
        (a[0], a[1]) = (AdminFacet.owner.selector, AdminFacet.diamondCut.selector);
        cuts[1] = IDiamondCut.FacetCut(address(new AdminFacet()), IDiamondCut.FacetCutAction.Add, a);
        diamond = address(new Diamond(cuts, Diamond.DiamondArgs({owner: address(this)})));
    }

    /// Each listed selector: its signature hashes to it, and the stub has a function for it.
    function _listed() internal returns (bytes4[] memory sels, string[] memory sigs) {
        sels = new bytes4[](1024);
        sigs = new string[](1024);
        uint256 n;
        for (string memory line = vm.readLine(LIST); bytes(line).length > 0; line = vm.readLine(LIST)) {
            if (bytes(line)[0] == "#") continue;
            string[] memory p = vm.split(line, " ");
            sels[n] = bytes4(vm.parseBytes(p[0]));
            sigs[n] = p[1];
            assertEq(sels[n], bytes4(keccak256(bytes(p[1]))), p[1]);
            n++;
        }
        vm.closeFile(LIST);
        assembly {
            mstore(sels, n)
            mstore(sigs, n)
        }
    }

    function test_everyLiveSelectorIsInTheStub() public {
        (bytes4[] memory sels, string[] memory sigs) = _listed();
        assertGt(sels.length, 0);
        for (uint256 i; i < sels.length; i++) {
            // All-zero arguments decode for any signature; a missing selector reverts (no fallback).
            (bool ok,) = stub.staticcall(abi.encodePacked(sels[i], new bytes(4096)));
            assertTrue(ok, string.concat("missing from DiamondABI: ", sigs[i]));
        }
    }

    function test_stubHasNoOtherFunction() public {
        (, string[] memory sigs) = _listed();
        string[] memory have = vm.parseJsonKeys(vm.readFile(ARTIFACT), ".methodIdentifiers");
        assertEq(have.length, sigs.length, "DiamondABI function count != live selector count");
        for (uint256 i; i < have.length; i++) {
            bool found;
            for (uint256 j; j < sigs.length && !found; j++) {
                found = keccak256(bytes(have[i])) == keccak256(bytes(sigs[j]));
            }
            assertTrue(found, string.concat("not routed by the diamond: ", have[i]));
        }
    }

    // The other tests compare the stub to the committed list only, so a list left behind by the code passed them.
    function test_listIsWhatDeployProdRoutes() public {
        (bytes4[] memory sels, string[] memory sigs) = _listed();
        IDiamondLoupe.Facet[] memory fs = IDiamondLoupe(new StubDeployHarness().deploy()).facets();
        uint256 routed;
        for (uint256 i; i < fs.length; i++) {
            for (uint256 j; j < fs[i].functionSelectors.length; j++) {
                bytes4 sel = fs[i].functionSelectors[j];
                bool found;
                for (uint256 k; k < sels.length && !found; k++) {
                    found = sels[k] == sel;
                }
                assertTrue(found, string.concat("routed, not listed: ", vm.toString(abi.encodePacked(sel))));
                routed++;
            }
        }
        for (uint256 k; k < sels.length; k++) {
            bool found;
            for (uint256 i; i < fs.length && !found; i++) {
                for (uint256 j; j < fs[i].functionSelectors.length && !found; j++) {
                    found = fs[i].functionSelectors[j] == sels[k];
                }
            }
            assertTrue(found, string.concat("listed, not routed: ", sigs[k]));
        }
        assertEq(routed, sels.length);
    }

    function test_unknownSelectorReverts() public {
        (bool ok,) = stub.call(abi.encodePacked(bytes4(0xdeadbeef), new bytes(4096)));
        assertFalse(ok);
        (ok,) = stub.call{value: 1}("");
        assertFalse(ok);
    }

    function test_emptyCutSetsSlotAndKeepsSelectors() public {
        bytes memory before = abi.encode(IDiamondLoupe(diamond).facets());
        vm.expectEmit(true, false, false, false, diamond);
        emit Upgraded(stub);
        IDiamondCut(diamond)
            .diamondCut(
                new IDiamondCut.FacetCut[](0), address(proxyInit), abi.encodeCall(DiamondProxyInit.init, (stub))
            );
        assertEq(vm.load(diamond, EIP1967_IMPLEMENTATION_SLOT), bytes32(uint256(uint160(stub))));
        assertEq(abi.encode(IDiamondLoupe(diamond).facets()), before);
        assertEq(AdminFacet(diamond).owner(), address(this));

        IDiamondCut(diamond)
            .diamondCut(new IDiamondCut.FacetCut[](0), address(proxyInit), abi.encodeCall(DiamondProxyInit.clear, ()));
        assertEq(vm.load(diamond, EIP1967_IMPLEMENTATION_SLOT), bytes32(0));
        assertEq(abi.encode(IDiamondLoupe(diamond).facets()), before);
    }

    function test_onlyOwnerCanCut() public {
        vm.prank(address(0xBEEF));
        vm.expectRevert("not the owner");
        IDiamondCut(diamond)
            .diamondCut(
                new IDiamondCut.FacetCut[](0), address(proxyInit), abi.encodeCall(DiamondProxyInit.init, (stub))
            );
    }

    function test_initRefusesImplWithoutCode() public {
        vm.expectRevert("DiamondProxyInit: impl has no code");
        IDiamondCut(diamond)
            .diamondCut(
                new IDiamondCut.FacetCut[](0),
                address(proxyInit),
                abi.encodeCall(DiamondProxyInit.init, (address(0xC0DE)))
            );
        assertEq(vm.load(diamond, EIP1967_IMPLEMENTATION_SLOT), bytes32(0));
    }

    function test_initOnlyByDelegatecall() public {
        vm.expectRevert("DiamondProxyInit: delegatecall only");
        proxyInit.init(stub);
        vm.expectRevert("DiamondProxyInit: delegatecall only");
        proxyInit.clear();
    }

    function test_scriptSetsSlotWhenStubMatchesLiveSelectors() public {
        (bytes4[] memory sels,) = _listed();
        LoupeMock m = new LoupeMock(sels);
        (address s, address i) = new SetDiamondProxyAbi().set(address(m), address(0), address(0));
        assertEq(vm.load(address(m), EIP1967_IMPLEMENTATION_SLOT), bytes32(uint256(uint160(s))));
        assertGt(i.code.length, 0);
    }

    function test_scriptRefusesStubWithUnroutedFunction() public {
        // As after a cut that removes requalifyMiner: the old stub would still list it.
        (bytes4[] memory sels,) = _listed();
        bytes4[] memory fewer = new bytes4[](sels.length - 1);
        uint256 k;
        for (uint256 i; i < sels.length; i++) {
            if (sels[i] != bytes4(0x84175488)) fewer[k++] = sels[i];
        }
        LoupeMock m = new LoupeMock(fewer);
        SetDiamondProxyAbi script = new SetDiamondProxyAbi();
        vm.expectRevert(
            bytes("SetDiamondProxyAbi: stub has requalifyMiner(uint256,string), which the diamond does not route")
        );
        script.set(address(m), address(0), address(0));
    }

    function test_scriptRefusesStubMissingALiveSelector() public {
        (bytes4[] memory sels,) = _listed();
        bytes4[] memory more = new bytes4[](sels.length + 1);
        for (uint256 i; i < sels.length; i++) {
            more[i] = sels[i];
        }
        more[sels.length] = 0xdeadbeef;
        LoupeMock m = new LoupeMock(more);
        SetDiamondProxyAbi script = new SetDiamondProxyAbi();
        vm.expectRevert(bytes("SetDiamondProxyAbi: stub lacks 0xdeadbeef"));
        script.set(address(m), address(0), address(0));
    }
}
