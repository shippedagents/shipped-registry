// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { console } from "forge-std/console.sol";
import { ShippedBase } from "./Base.t.sol";
import { StaticCallCheck } from "../src/checks/StaticCallCheck.sol";
import { DeedRenderer } from "../src/render/DeedRenderer.sol";
import { IShippedDeeds, ProjectKind, Terms } from "../src/interfaces/IShipped.sol";

contract DeedRendererTest is ShippedBase {
    // The rendered samples are written here for inspection; cache/ is not in git, so a fresh
    // clone has to make the folder before the first write.
    function setUp() public override {
        super.setUp();
        vm.createDir("./cache/render", true);
    }

    bytes internal constant JSON_PREFIX = "data:application/json;base64,";
    bytes internal constant IMAGE_KEY = '"image":"data:image/svg+xml;base64,';
    /// The gold slab behind a shipped record's word; the mark's S is gold too but is drawn
    /// differently.
    bytes internal constant GOLD_SLAB = '<path d="M140 356H548L460 516H52Z" fill="#DABA91"/>';
    /// How each kind of record sets its word: black on the slab, a white ring, solid white.
    bytes internal constant ON_GOLD = '<g fill="#050506" text-anchor="middle"';
    bytes internal constant RING =
        '<g fill="none" stroke="#EDEBE6" stroke-width="3" text-anchor="middle"';
    bytes internal constant SOLID = '<g fill="#EDEBE6" text-anchor="middle"';
    bytes internal constant SHEAR = ') skewX(-28.8)">';

    enum Look {
        Gold,
        Ring,
        Struck
    }

    function _startsWith(string memory s, string memory prefix) internal pure returns (bool) {
        bytes memory a = bytes(s);
        bytes memory b = bytes(prefix);
        if (a.length < b.length) return false;
        for (uint256 i; i < b.length; ++i) {
            if (a[i] != b[i]) return false;
        }
        return true;
    }

    /// Where `needle` first occurs in `hay`, or `type(uint256).max`.
    function _indexOf(bytes memory hay, bytes memory needle, uint256 from)
        internal
        pure
        returns (uint256)
    {
        if (needle.length > hay.length) return type(uint256).max;
        for (uint256 i = from; i + needle.length <= hay.length; ++i) {
            uint256 k;
            while (k < needle.length && hay[i + k] == needle[k]) ++k;
            if (k == needle.length) return i;
        }
        return type(uint256).max;
    }

    function _contains(bytes memory hay, bytes memory needle) internal pure returns (bool) {
        return _indexOf(hay, needle, 0) != type(uint256).max;
    }

    function _sub(bytes memory s, uint256 start, uint256 end)
        internal
        pure
        returns (bytes memory out)
    {
        out = new bytes(end - start);
        for (uint256 i; i < out.length; ++i) {
            out[i] = s[start + i];
        }
    }

    function _sextet(bytes1 c) internal pure returns (uint256) {
        uint8 x = uint8(c);
        if (x >= 0x41 && x <= 0x5A) return x - 0x41;
        if (x >= 0x61 && x <= 0x7A) return x - 0x61 + 26;
        if (x >= 0x30 && x <= 0x39) return x - 0x30 + 52;
        if (x == 0x2B) return 62;
        if (x == 0x2F) return 63;
        return 0;
    }

    function _decode64(bytes memory s, uint256 start, uint256 end)
        internal
        pure
        returns (bytes memory out)
    {
        uint256 pad = s[end - 1] == "=" ? (s[end - 2] == "=" ? 2 : 1) : 0;
        out = new bytes((end - start) / 4 * 3 - pad);
        uint256 j;
        for (uint256 i = start; i < end; i += 4) {
            uint256 n = (_sextet(s[i]) << 18) | (_sextet(s[i + 1]) << 12) | (_sextet(s[i + 2]) << 6)
                | _sextet(s[i + 3]);
            for (uint256 k; k < 3 && j < out.length; ++k) {
                out[j++] = bytes1(uint8(n >> (16 - 8 * k)));
            }
        }
    }

    /// The metadata a token URI carries, and the SVG inside it, both decoded.
    function _parts(string memory uri) internal pure returns (bytes memory json, bytes memory svg) {
        bytes memory u = bytes(uri);
        json = _decode64(u, JSON_PREFIX.length, u.length);
        uint256 start = _indexOf(json, IMAGE_KEY, 0) + IMAGE_KEY.length;
        uint256 end = _indexOf(json, '"', start);
        svg = _decode64(json, start, end);
    }

    /// Whether the bytes are text that XML and strict JSON parsers accept: well-formed UTF-8
    /// with no overlong forms, no surrogates and nothing past U+10FFFF, and none of the
    /// characters XML 1.0 forbids (controls other than tab and line breaks, U+FFFE, U+FFFF).
    function _parsesAsText(bytes memory b) internal pure returns (bool) {
        uint256 i;
        while (i < b.length) {
            uint8 c = uint8(b[i]);
            uint256 n;
            uint256 cp;
            if (c < 0x80) {
                if (c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) return false;
                ++i;
                continue;
            } else if ((c & 0xE0) == 0xC0) {
                (n, cp) = (2, c & 0x1F);
            } else if ((c & 0xF0) == 0xE0) {
                (n, cp) = (3, c & 0x0F);
            } else if ((c & 0xF8) == 0xF0) {
                (n, cp) = (4, c & 0x07);
            } else {
                return false;
            }
            if (i + n > b.length) return false;
            for (uint256 k = 1; k < n; ++k) {
                uint8 x = uint8(b[i + k]);
                if ((x & 0xC0) != 0x80) return false;
                cp = (cp << 6) | (x & 0x3F);
            }
            uint256 least = n == 2 ? 0x80 : n == 3 ? 0x800 : 0x10000;
            if (cp < least || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) return false;
            if (cp == 0xFFFE || cp == 0xFFFF) return false;
            i += n;
        }
        return true;
    }

    function _nameChar(bytes1 c) internal pure returns (bool) {
        return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9")
            || c == "-" || c == ":" || c == "_" || c == ".";
    }

    /// Whether an "&" at `i` starts one of the five entities XML defines.
    function _entity(bytes memory s, uint256 i) internal pure returns (bool) {
        bytes[5] memory names = [bytes("&amp;"), "&lt;", "&gt;", "&quot;", "&apos;"];
        for (uint256 k; k < 5; ++k) {
            if (
                i + names[k].length <= s.length
                    && keccak256(_sub(s, i, i + names[k].length)) == keccak256(names[k])
            ) {
                return true;
            }
        }
        return false;
    }

    /// Whether the SVG is well-formed XML: one root element, every tag closed in order, every
    /// attribute value quoted, no "<" inside a value, no text outside the root, and every "&"
    /// the start of an entity. The samples written to cache/render can also be run through xmllint.
    function _xmlOk(bytes memory s) internal pure returns (bool) {
        bytes32[16] memory open;
        uint256 depth;
        uint256 roots;
        uint256 i;
        while (i < s.length) {
            if (s[i] != "<") {
                if (depth == 0 || (s[i] == "&" && !_entity(s, i))) return false;
                ++i;
                continue;
            }
            bool closing = i + 1 < s.length && s[i + 1] == "/";
            uint256 j = closing ? i + 2 : i + 1;
            uint256 nameStart = j;
            while (j < s.length && _nameChar(s[j])) ++j;
            if (j == nameStart || j >= s.length) return false;
            bytes32 name = keccak256(_sub(s, nameStart, j));
            if (closing) {
                if (s[j] != ">" || depth == 0 || open[depth - 1] != name) return false;
                --depth;
                i = j + 1;
                continue;
            }
            if (depth == 0) ++roots;
            (bool ok, uint256 next, bool selfClosing) = _attributes(s, j);
            if (!ok) return false;
            if (!selfClosing) open[depth++] = name;
            i = next;
        }
        return depth == 0 && roots == 1;
    }

    /// Reads a tag's attributes from `j` to its closing ">" or "/>".
    function _attributes(bytes memory s, uint256 j)
        internal
        pure
        returns (bool ok, uint256 next, bool selfClosing)
    {
        while (true) {
            uint256 spaces = j;
            while (j < s.length && s[j] == " ") ++j;
            if (j >= s.length) return (false, j, false);
            if (s[j] == ">") return (true, j + 1, false);
            if (s[j] == "/") return (j + 1 < s.length && s[j + 1] == ">", j + 2, true);
            if (j == spaces) return (false, j, false);
            uint256 a = j;
            while (j < s.length && _nameChar(s[j])) ++j;
            if (j == a || j + 1 >= s.length || s[j] != "=") return (false, j, false);
            bytes1 quote = s[j + 1];
            if (quote != '"' && quote != "'") return (false, j, false);
            j += 2;
            while (j < s.length && s[j] != quote) {
                if (s[j] == "<" || (s[j] == "&" && !_entity(s, j))) return (false, j, false);
                ++j;
            }
            if (j >= s.length) return (false, j, false);
            ++j;
        }
    }

    function _isHex(bytes1 c) internal pure returns (bool) {
        return (c >= "0" && c <= "9") || (c >= "a" && c <= "f") || (c >= "A" && c <= "F");
    }

    /// Whether the metadata has the shape strict JSON parsers need: no raw control characters
    /// and only valid escapes inside strings, and brackets that balance outside them, with
    /// nothing after the top-level object. The samples written to cache/render can also be run through jq.
    function _jsonOk(bytes memory s) internal pure returns (bool) {
        uint256 depth;
        bool inString;
        for (uint256 i; i < s.length; ++i) {
            bytes1 c = s[i];
            if (inString) {
                if (uint8(c) < 0x20) return false;
                if (c == '"') {
                    inString = false;
                } else if (c == "\\") {
                    if (i + 1 >= s.length) return false;
                    bytes1 e = s[++i];
                    if (e == "u") {
                        if (i + 4 >= s.length) return false;
                        for (uint256 k = 1; k <= 4; ++k) {
                            if (!_isHex(s[i + k])) return false;
                        }
                        i += 4;
                    } else if (
                        e != '"' && e != "\\" && e != "/" && e != "b" && e != "f" && e != "n"
                            && e != "r" && e != "t"
                    ) {
                        return false;
                    }
                }
            } else if (c == '"') {
                inString = true;
            } else if (c == "{" || c == "[") {
                ++depth;
            } else if (c == "}" || c == "]") {
                if (depth == 0) return false;
                if (--depth == 0 && i != s.length - 1) return false;
            }
        }
        return !inString && depth == 0;
    }

    /// Decodes a token URI and checks that both layers parse.
    function _check(string memory uri) internal pure returns (bytes memory json, bytes memory svg) {
        assertTrue(_startsWith(uri, string(JSON_PREFIX)), "a JSON data URI");
        (json, svg) = _parts(uri);
        assertTrue(_parsesAsText(json), "the metadata is valid text");
        assertTrue(_parsesAsText(svg), "the image is valid text");
        assertTrue(_jsonOk(json), "the metadata is well-formed JSON");
        assertTrue(_xmlOk(svg), "the image is well-formed XML");
    }

    function _assertText(string memory uri) internal pure returns (bytes memory, bytes memory) {
        return _check(uri);
    }

    /// The title's lines as drawn, joined with "|".
    function _titleLines(bytes memory svg) internal pure returns (string memory out) {
        uint256 i = _indexOf(svg, 'font-weight="300"', 0);
        uint256 end = _indexOf(svg, "</g>", i);
        bool first = true;
        while (true) {
            uint256 tag = _indexOf(svg, "<text ", i);
            if (tag > end) break;
            uint256 start = _indexOf(svg, ">", tag) + 1;
            uint256 stop = _indexOf(svg, "</text>", start);
            out = string.concat(out, first ? "" : "|", string(_sub(svg, start, stop)));
            first = false;
            i = stop;
        }
    }

    /// An address the way the label shortens it.
    function _shortOf(address account) internal pure returns (string memory) {
        bytes memory full = bytes(vm.toString(account));
        return string.concat(string(_sub(full, 0, 6)), unicode"…", string(_sub(full, 38, 42)));
    }

    function _save(string memory name, string memory uri) internal {
        vm.writeFile(string.concat("./cache/render/sample-", name, ".txt"), uri);
    }

    function _deedSide(uint256 id, bool creatorSide)
        internal
        view
        returns (bytes memory, bytes memory)
    {
        return _check(registry.tokenURI(id * 2 + (creatorSide ? 0 : 1)));
    }

    /// A deed token keeps its small outlined stamp at the foot: no verdict, no strike, no gold.
    function _assertStamp(bytes memory svg, string memory word) internal pure {
        assertTrue(_contains(svg, bytes(string.concat('">', word, "</text></svg>"))), word);
        assertTrue(
            _contains(svg, 'Z" fill="none" stroke="#EDEBE6" stroke-width="1.5"/>'), "outlined"
        );
        assertFalse(_contains(svg, SHEAR), "no verdict on a deed token");
        assertFalse(_contains(svg, GOLD_SLAB), "no gold on a deed token");
        assertFalse(_contains(svg, 'fill-opacity=".5"'), "a deed token's title is not struck");
        assertTrue(
            _contains(svg, "M25 320.5H575M25 400.5H575M25 480.5H575M25 560.5H575M25 640.5H575"),
            "the rows of a deed token"
        );
    }

    /// A record's verdict: its lines in order, the last closing the image, set the one way its
    /// outcome calls for, and every line inside the card's margins.
    function _assertVerdict(bytes memory svg, string memory first, string memory second, Look look)
        internal
        pure
    {
        bool two = bytes(second).length != 0;
        string memory last = two ? second : first;
        assertTrue(_contains(svg, bytes.concat(SHEAR, bytes(last), "</text></g></svg>")), last);
        if (two) {
            assertTrue(_contains(svg, bytes.concat(SHEAR, bytes(first), "</text><text ")), first);
        }
        assertEq(_contains(svg, GOLD_SLAB), look == Look.Gold, "gold only when shipped");
        assertEq(_contains(svg, ON_GOLD), look == Look.Gold, "black on the slab");
        assertEq(_contains(svg, RING), look == Look.Ring, "a ring for the outcomes in between");
        assertEq(_contains(svg, SOLID), look == Look.Struck, "solid white for a missed promise");
        assertEq(_contains(svg, 'fill-opacity=".5"'), look == Look.Struck, "dimmed when struck");
        assertEq(_contains(svg, '<path d="M44 '), look == Look.Struck, "struck through");
        assertFalse(_contains(svg, 'stroke-width="1.5"/>'), "no small stamp on a record");
        assertTrue(
            _contains(svg, "M25 320.5H575M25 552.5H575M25 608.5H575M25 664.5H575M25 720.5H575"),
            "the rows of a record"
        );
        _assertVerdictFits(svg, look == Look.Gold);
    }

    /// A bold capital of Helvetica and Arial, the faces most wallets fall back to for the
    /// verdict, in thousandths of an em.
    function _boldCap(bytes1 c) internal pure returns (uint256) {
        uint16[26] memory w = [
            uint16(722),
            722,
            722,
            722,
            667,
            611,
            778,
            722,
            278,
            556,
            722,
            611,
            833,
            722,
            778,
            667,
            778,
            722,
            667,
            611,
            722,
            667,
            944,
            667,
            667,
            611
        ];
        return w[uint8(c) - 0x41];
    }

    /// The whole number written at `i`, and where it ends.
    function _number(bytes memory s, uint256 i) internal pure returns (uint256 n, uint256 end) {
        while (s[i] >= "0" && s[i] <= "9") {
            n = n * 10 + uint8(s[i]) - 0x30;
            ++i;
        }
        end = i;
    }

    /// Each line of the verdict, measured in that bold face with the shear carrying its
    /// capitals' tops right by 0.55 of their height (0.716 of an em), stays inside the band
    /// between the title and the fields, and on a shipped record inside the gold slab with room
    /// to spare.
    function _assertVerdictFits(bytes memory svg, bool gold) internal pure {
        uint256 i = _indexOf(svg, '" text-anchor="middle" font-family="Geist', 0);
        (uint256 size,) = _number(svg, _indexOf(svg, 'font-size="', i) + 11);
        uint256 lines;
        while (true) {
            uint256 t = _indexOf(svg, "translate(", i);
            if (t == type(uint256).max) break;
            (uint256 x, uint256 e) = _number(svg, t + 10);
            (uint256 y,) = _number(svg, e + 1);
            i = _indexOf(svg, SHEAR, e) + SHEAR.length;
            uint256 width;
            for (; svg[i] != "<"; ++i) {
                width += _boldCap(svg[i]);
            }
            width = width * size / 1000;
            uint256 cap = size * 716 / 1000;
            uint256 right = x + width / 2 + cap * 55 / 100;
            if (gold) {
                assertGe(x, 52 + (516 - y) * 55 / 100 + 24 + width / 2, "clear of the slab's left");
                assertLe(right + 24, 460 + (516 - y + cap) * 55 / 100, "clear of the slab's right");
                assertGe(y - cap, 356 + 24, "under the slab's top");
                assertLe(y, 516 - 24, "over the slab's foot");
            } else {
                assertGe(x, 52 + width / 2, "inside the left margin");
                assertLe(right, 548, "inside the right margin");
                assertGe(y - cap, 320 + 16, "under the title");
                assertLe(y, 552 - 16, "over the fields");
            }
            ++lines;
        }
        assertGt(lines, 0, "a verdict");
    }

    function _assertTrait(bytes memory json, string memory name, string memory value)
        internal
        pure
    {
        assertTrue(
            _contains(
                json, bytes(string.concat('{"trait_type":"', name, '","value":"', value, '"}'))
            ),
            string.concat(name, ": ", value)
        );
    }

    function test_liveTokensAndRecordRender() public {
        uint256 id = _create(_terms(), 2.5 ether);
        string memory creatorSide = registry.tokenURI(id * 2);
        string memory holderSide = registry.tokenURI(id * 2 + 1);
        _check(creatorSide);
        _check(holderSide);
        vm.writeFile("./cache/render/remainder.txt", creatorSide);
        vm.prank(verifier);
        registry.rule(id, 10_000, "shipped");
        string memory record = records.tokenURI(id);
        _check(record);
        vm.writeFile("./cache/render/record-shipped.txt", record);
    }

    function test_everyLiveStateRenders() public {
        Terms memory t = _withPanel(_terms());
        uint256 id = _create(t, 2.5 ether);

        (bytes memory json, bytes memory svg) = _deedSide(id, true);
        _assertStamp(svg, "OPEN");
        assertTrue(_contains(svg, ">CREATOR SIDE<"));
        assertTrue(_contains(svg, ">RELEASED TO THE CREATOR ON DELIVERY<"));
        assertTrue(_contains(svg, ">BOND No. 000001<"));
        assertTrue(_contains(svg, ">2.5 WETH<"), "the bond");
        assertTrue(_contains(svg, ">Paid to holders<"), "what silence does");
        assertTrue(_contains(svg, bytes(string.concat(">", _shortOf(verifier), "<"))));
        assertTrue(
            _contains(
                json, '"name":"Bond No. 000001, creator side: Mainnet v2 live with limit orders"'
            )
        );
        _assertTrait(json, "Side", "Creator side");
        _assertTrait(json, "State", "Open");
        _assertTrait(json, "Asset", "WETH");
        _assertTrait(json, "Bond", "2.5");
        _assertTrait(json, "Verifier", vm.toString(verifier));
        assertTrue(_contains(json, '{"display_type":"date","trait_type":"Due","value":1801209600}'));
        _save("open-creator", registry.tokenURI(id * 2));

        (json, svg) = _deedSide(id, false);
        _assertStamp(svg, "OPEN");
        assertTrue(_contains(svg, ">HOLDER SIDE<"));
        assertTrue(_contains(svg, ">PAID TO HOLDERS IF NOT DELIVERED<"));
        assertTrue(
            _contains(
                json, '"name":"Bond No. 000001, holder side: Mainnet v2 live with limit orders"'
            )
        );
        _assertTrait(json, "Side", "Holder side");
        _save("open-holder", registry.tokenURI(id * 2 + 1));

        vm.warp(t.deadline + 1);
        (json, svg) = _deedSide(id, true);
        _assertStamp(svg, "DUE");
        _assertTrait(json, "State", "Due");
        _save("due-creator", registry.tokenURI(id * 2));
        _save("due-holder", registry.tokenURI(id * 2 + 1));

        vm.prank(verifier);
        registry.rule(id, 0, "missed");
        (json, svg) = _deedSide(id, true);
        _assertStamp(svg, "IN REVIEW");
        _assertTrait(json, "State", "In review");
        _save("review-creator", registry.tokenURI(id * 2));
        _save("review-holder", registry.tokenURI(id * 2 + 1));

        // Once the appeal window closes, the ruling stands and waits to be finalized.
        uint256 ruledAt = block.timestamp;
        vm.warp(ruledAt + t.appealWindow + 1);
        (json, svg) = _deedSide(id, true);
        _assertStamp(svg, "RULED");
        _assertTrait(json, "State", "Ruled");
        _save("ruled-creator", registry.tokenURI(id * 2));
        vm.warp(ruledAt + t.appealWindow);

        vm.prank(alice);
        registry.appeal(id, "it shipped");
        (json, svg) = _deedSide(id, false);
        _assertStamp(svg, "APPEALED");
        _assertTrait(json, "State", "Appealed");
        _save("appealed-creator", registry.tokenURI(id * 2));
        _save("appealed-holder", registry.tokenURI(id * 2 + 1));

        // An appeal the panel leaves past its window reads as ruled too.
        uint256 appealedAt = block.timestamp;
        vm.warp(appealedAt + t.panelWindow + 1);
        (, svg) = _deedSide(id, false);
        _assertStamp(svg, "RULED");
        vm.warp(appealedAt + t.panelWindow);

        vm.prank(panel);
        registry.decideAppeal(id, true, 10_000, "it shipped");
        (json, svg) = _check(records.tokenURI(id));
        _assertVerdict(svg, "SHIPPED", "", Look.Gold);
        assertTrue(_contains(svg, ">ACCEPTED ON APPEAL<"));
        _save("record-shipped-on-appeal", records.tokenURI(id));
    }

    function test_numbersCountFromTheFirstBond() public {
        DeedRenderer counted = new DeedRenderer(IShippedDeeds(address(registry)), 2);
        vm.prank(owner);
        registry.setRenderer(address(counted));
        uint256 test = _create(_terms(), 1 ether);
        uint256 first = _create(_terms(), 1 ether);

        (bytes memory json, bytes memory svg) = _deedSide(test, true);
        assertTrue(_contains(svg, ">BOND No. TEST<"));
        assertTrue(_contains(json, '"name":"Bond No. TEST, creator side: '));
        (json, svg) = _deedSide(first, false);
        assertTrue(_contains(svg, ">BOND No. 000001<"));
        assertTrue(_contains(json, '"name":"Bond No. 000001, holder side: '));

        vm.prank(verifier);
        registry.rule(first, 10_000, "shipped");
        (json, svg) = _check(records.tokenURI(first));
        assertTrue(_contains(svg, ">BOND No. 000001<"));
        assertTrue(_contains(json, '"name":"Record of bond No. 000001: '));
    }

    function test_noBondIsNumberedZero() public {
        vm.expectRevert();
        new DeedRenderer(IShippedDeeds(address(registry)), 0);
    }

    function test_aNamedPayoutShowsItsAddress() public {
        Terms memory t = _terms();
        t.project = address(0);
        t.projectKind = ProjectKind.None;
        t.refundTo = bob;
        t.defaultRemainderBps = 2_500;
        weth.mint(creator, 10_000 ether);
        uint256 id = _create(t, 5_000 ether);
        (bytes memory json, bytes memory svg) = _deedSide(id, false);
        string memory short = _shortOf(bob);
        assertTrue(_contains(svg, ">PAYOUT SIDE<"));
        assertTrue(_contains(svg, bytes(string.concat(">PAID TO ", short, " IF NOT DELIVERED<"))));
        assertTrue(_contains(svg, bytes(string.concat(">25% to the creator, 75% to ", short, "<"))));
        assertTrue(_contains(svg, ">None<"), "no project");
        assertTrue(_contains(svg, ">5,000 WETH<"), "grouped in thousands");
        _assertTrait(json, "Side", "Payout side");
        assertTrue(_contains(json, '"name":"Bond No. 000001, payout side: '));
        _save("open-payout", registry.tokenURI(id * 2 + 1));

        // With nothing to the creator, a bond nobody rules on is paid to the named address, and
        // the record names it in its checksum case.
        t.defaultRemainderBps = 0;
        id = _create(t, 1 ether);
        (, svg) = _deedSide(id, false);
        assertTrue(_contains(svg, bytes(string.concat(">Paid to ", short, "<"))));
        vm.warp(t.deadline + t.verifierGrace + 1);
        registry.settleDefault(id);
        _record(id, "EXPIRED", string.concat("NO RULING, PAID TO ", short), "Expired", Look.Struck);
        _save("record-expired-payout", records.tokenURI(id));
    }

    /// Settles a fresh deed one way and checks its record: the verdict, the band, the trait.
    function _record(
        uint256 id,
        string memory word,
        string memory line,
        string memory state,
        Look look
    ) internal view returns (bytes memory json, bytes memory svg) {
        string memory uri = records.tokenURI(id);
        (json, svg) = _check(uri);
        bytes memory w = bytes(word);
        uint256 space = _indexOf(w, " ", 0);
        if (space == type(uint256).max) {
            _assertVerdict(svg, word, "", look);
        } else {
            _assertVerdict(
                svg, string(_sub(w, 0, space)), string(_sub(w, space + 1, w.length)), look
            );
        }
        assertTrue(_contains(svg, ">RECORD<"));
        assertTrue(_contains(svg, bytes(string.concat(">", line, "<"))), line);
        _assertTrait(json, "State", state);
        assertFalse(_contains(json, '"trait_type":"Side"'), "a record has no side");
    }

    function test_everyOutcomeRenders() public {
        uint256 id = _create(_terms(), 2.5 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "");
        (bytes memory json, bytes memory svg) =
            _record(id, "SHIPPED", "ACCEPTED BY THE VERIFIER", "Shipped", Look.Gold);
        assertTrue(
            _contains(json, '"name":"Record of bond No. 000001: Mainnet v2 live with limit orders"')
        );
        assertTrue(_contains(svg, ">BOND SETTLED<"));
        assertTrue(_contains(svg, ">100% to creator<"));
        assertTrue(_contains(svg, bytes.concat(SHEAR, "SHIPPED</text>")), "the word on the slab");
        _save("record-shipped", records.tokenURI(id));

        Terms memory t = _terms();
        id = _create(t, 2.5 ether);
        vm.warp(t.deadline + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "");
        _record(id, "NOT SHIPPED", "REJECTED BY THE VERIFIER", "Not shipped", Look.Struck);
        _save("record-not-shipped", records.tokenURI(id));

        t = _terms();
        t.allowPartial = true;
        t.asset = address(usd);
        id = _create(t, 1_234_567_891);
        vm.warp(t.deadline + 1);
        vm.prank(verifier);
        registry.rule(id, 6_250, "");
        (, svg) = _record(id, "PARTIAL", "PARTIAL DELIVERY", "Partial", Look.Ring);
        assertTrue(_contains(svg, ">62.5% to creator<"));
        _save("record-partial", records.tokenURI(id));

        id = _create(_terms(), 2.5 ether);
        vm.prank(creator);
        registry.concede(id, "");
        _record(id, "CONCEDED", "CONCEDED BY THE CREATOR", "Conceded", Look.Struck);
        _save("record-conceded", records.tokenURI(id));

        t = _terms();
        id = _create(t, 2.5 ether);
        vm.warp(t.deadline + 1);
        vm.prank(verifier);
        registry.ruleInvalid(id, "");
        _record(id, "VOID", "MILESTONE VOIDED", "Void", Look.Ring);
        _save("record-void", records.tokenURI(id));

        t = _terms();
        id = _create(t, 2.5 ether);
        vm.warp(t.deadline + t.verifierGrace + 1);
        registry.settleDefault(id);
        _record(id, "EXPIRED", "NO RULING, PAID TO HOLDERS", "Expired", Look.Struck);
        _save("record-expired", records.tokenURI(id));

        t = _terms();
        t.defaultRemainderBps = 10_000;
        id = _create(t, 2.5 ether);
        (, svg) = _deedSide(id, true);
        assertTrue(_contains(svg, ">Released to the creator<"));
        vm.warp(t.deadline + t.verifierGrace + 1);
        registry.settleDefault(id);
        _record(id, "UNRULED", "NO RULING, RELEASED TO THE CREATOR", "Unruled", Look.Ring);
        _save("record-unruled", records.tokenURI(id));
    }

    function test_outcomesOnAppealAndByCheck() public {
        Terms memory t = _withPanel(_terms());
        uint256 id = _create(t, 2.5 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "");
        vm.prank(alice);
        registry.appeal(id, "");
        vm.prank(panel);
        registry.decideAppeal(id, true, 0, "");
        _record(id, "NOT SHIPPED", "REJECTED ON APPEAL", "Not shipped", Look.Struck);
        _save("record-not-shipped-on-appeal", records.tokenURI(id));

        t = _terms();
        t.verifier = address(0);
        t.verifierGrace = 0;
        t.check = address(staticCheck);
        t.checkData = abi.encode(
            address(nft), abi.encodeWithSignature("totalSupply()"), StaticCallCheck.Op.Gte, 1
        );
        id = _create(t, 2.5 ether);
        (, bytes memory svg) = _deedSide(id, true);
        assertTrue(_contains(svg, ">On-chain check<"));
        nft.mint(alice);
        registry.markCheck(id);
        vm.warp(block.timestamp + 1 hours);
        assertTrue(registry.confirmCheck(id));
        (bytes memory json,) = _record(id, "SHIPPED", "PROVEN ON CHAIN", "Shipped", Look.Gold);
        _assertTrait(json, "Verifier", "On-chain check");
        _save("record-proven-on-chain", records.tokenURI(id));
    }

    function _count(bytes memory hay, bytes memory needle) internal pure returns (uint256 n) {
        uint256 i = _indexOf(hay, needle, 0);
        while (i != type(uint256).max) {
            ++n;
            i = _indexOf(hay, needle, i + needle.length);
        }
    }

    /// A missed promise is struck through, two rules to a line, each from just before its line
    /// to just past its measured end: the line's width in the title face, plus 8 either side.
    /// The title is all still there under the rules.
    function test_aMissedPromiseIsStruckThrough() public {
        Terms memory t = _terms();
        uint256 id = _create(t, 2.5 ether);
        Terms memory long = _terms();
        long.title =
            "SHIP THE IOS AND ANDROID APPS TO BOTH STORES WITH SIGN IN, PUSH ALERTS AND OFFLINE SYNC";
        uint256 longId = _create(long, 1 ether);
        vm.warp(t.deadline + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "");
        (, bytes memory svg) = _check(records.tokenURI(id));
        assertEq(_titleLines(svg), "Mainnet v2 live with|limit orders");
        assertTrue(
            _contains(
                svg,
                '</g><path d="M44 185h469M44 194h469M44 237h269M44 246h269" stroke="#EDEBE6" stroke-width="5"/>'
            )
        );

        // A four-line title is struck at its own size, line by line.
        vm.prank(creator);
        registry.concede(longId, "");
        (, svg) = _check(records.tokenURI(longId));
        assertTrue(_contains(svg, 'font-size="31"'));
        assertEq(_count(bytes(_titleLines(svg)), "|"), 3, "four lines");
        assertEq(_count(svg, "M44 "), 8, "two rules to each line");
        assertTrue(_contains(svg, '" stroke="#EDEBE6" stroke-width="3"/>'));
        _assertVerdict(svg, "CONCEDED", "", Look.Struck);
        _save("record-conceded-long", records.tokenURI(longId));
    }

    function test_markupInTheTitleIsEscaped() public {
        Terms memory t = _terms();
        t.title = "Ship <b>v2</b> & \"more\" 'soon'";
        t.milestone = "A milestone with <tags> & \"quotes\" and a back\\slash.";
        uint256 id = _create(t, 1 ether);
        (bytes memory json, bytes memory svg) = _deedSide(id, true);
        assertEq(
            _titleLines(svg), "Ship &lt;b&gt;v2&lt;/b&gt; &amp;|&quot;more&quot; &apos;soon&apos;"
        );
        assertTrue(
            _contains(
                json, '"name":"Bond No. 000001, creator side: Ship <b>v2</b> & \\"more\\" \'soon\'"'
            )
        );
        assertTrue(
            _contains(
                json, '"description":"A milestone with <tags> & \\"quotes\\" and a back\\\\slash."'
            )
        );
        _save("markup", registry.tokenURI(id * 2));
    }

    function test_titlesBreakByWidth() public {
        Terms memory t = _terms();
        t.title = "Ship";
        uint256 id = _create(t, 1 ether);
        (, bytes memory svg) = _deedSide(id, true);
        assertEq(_titleLines(svg), "Ship");
        assertTrue(_contains(svg, 'font-size="48"'), "a short title sets large");

        (, svg) = _deedSide(_create(_terms(), 1 ether), true);
        assertEq(_titleLines(svg), "Mainnet v2 live with|limit orders");

        // 96 bytes, the longest a title can be, still fits whole on four lines.
        t.title =
            "Ship the iOS and Android apps to both stores with sign in, push alerts and offline sync";
        while (bytes(t.title).length < 96) t.title = string.concat(t.title, " ok");
        assertEq(bytes(t.title).length, 96);
        (, svg) = _deedSide(_create(t, 1 ether), true);
        assertFalse(_contains(svg, unicode"…<"), "no ellipsis");
        assertTrue(_contains(svg, 'font-size="31"'));

        // Capitals set wider than lower case, so the same title in capitals needs a smaller size.
        t.title = "MAINNET V2 LIVE WITH LIMIT ORDERS";
        (, svg) = _deedSide(_create(t, 1 ether), true);
        assertEq(_titleLines(svg), "MAINNET V2 LIVE WITH|LIMIT ORDERS");
        assertTrue(_contains(svg, 'font-size="38"'));

        // A word wider than a line breaks inside itself, at a character, and what does not fit
        // in four lines ends in an ellipsis.
        t.title = string(new bytes(96));
        bytes memory w = bytes(t.title);
        for (uint256 i; i < w.length; ++i) {
            w[i] = "W";
        }
        (, svg) = _deedSide(_create(t, 1 ether), true);
        assertTrue(_contains(svg, unicode"…<"), "an ellipsis");
        assertTrue(_contains(svg, 'font-size="31"'));

        // Multibyte text is broken between characters, never inside one.
        t.title =
            unicode"日本語のタイトルが長くても文字の途中で切れることはありません";
        (, svg) = _deedSide(_create(t, 1 ether), true);
        assertEq(
            _titleLines(svg),
            unicode"日本語のタイトルが長くて|も文字の途中で切れること|はありません"
        );
        _save("cjk", registry.tokenURI(_create(t, 1 ether) * 2));
    }

    function test_amountsReadLikeTheApp() public {
        Terms memory t = _terms();
        t.asset = address(usd);
        uint256 id = _create(t, 1_234_567_891);
        (bytes memory json, bytes memory svg) = _deedSide(id, true);
        assertTrue(_contains(svg, ">1,234.56 USDG<"), "two decimals, cut, grouped");
        _assertTrait(json, "Bond", "1,234.56");

        id = _create(_terms(), 1);
        (, svg) = _deedSide(id, true);
        assertTrue(_contains(svg, ">&lt; 0.0001 WETH<"), "too small to show");

        weth.mint(creator, 2_000_000 ether);
        id = _create(_terms(), 1_000_000.5 ether);
        (, svg) = _deedSide(id, true);
        assertTrue(_contains(svg, ">1,000,000.5 WETH<"));

        t = _terms();
        t.defaultRemainderBps = 3_333;
        id = _create(t, 1 ether);
        (, svg) = _deedSide(id, false);
        assertTrue(_contains(svg, ">33.33% to the creator, 66.67% to holders<"));
    }

    function test_hostileTextStillRenders() public {
        Terms memory t = _terms();
        t.title =
            unicode"Ship \"v2\" <script>alert(1)</script> & more 🚀 ünïcødé wrapping text here";
        bytes memory long = new bytes(2_048);
        for (uint256 i; i < long.length; ++i) {
            long[i] = i % 97 == 0 ? bytes1("\n") : i % 13 == 0 ? bytes1('"') : bytes1("a");
        }
        t.milestone = string(long);
        t.asset = address(usd);
        uint256 id = _create(t, 1_234_567_891);
        string memory uri = registry.tokenURI(id * 2);
        _check(uri);
        vm.writeFile("./cache/render/hostile.txt", uri);
        _save("hostile", uri);
        vm.warp(T0 + 15 days);
        vm.prank(verifier);
        registry.rule(id, 0, "missed");
        _check(records.tokenURI(id));
        vm.writeFile("./cache/render/record-refunded.txt", records.tokenURI(id));
    }

    /// The longest title and milestone the registry accepts, measured for both images. An
    /// eth_call on most nodes stops at 30M or 50M gas.
    function test_renderFitsInAnEthCall() public {
        bytes memory milestone = new bytes(2_048);
        for (uint256 i; i < milestone.length; ++i) {
            milestone[i] = bytes1(uint8(i % 32));
        }
        // Narrow letters make the longest lines; wide ones take every size the title tries and
        // four struck lines on a conceded record, the heaviest record to draw.
        bytes1[3] memory letters = [bytes1("i"), "m", "W"];
        uint256 deedGas;
        uint256 recordGas;
        for (uint256 k; k < letters.length; ++k) {
            Terms memory t = _terms();
            bytes memory title = new bytes(96);
            for (uint256 i; i < title.length; ++i) {
                title[i] = i % 7 == 6 ? bytes1(" ") : letters[k];
            }
            t.title = string(title);
            t.milestone = string(milestone);
            uint256 id = _create(t, 1 ether);

            uint256 before = gasleft();
            renderer.deedURI(id * 2);
            uint256 used = before - gasleft();
            if (used > deedGas) deedGas = used;
            vm.prank(creator);
            registry.concede(id, "");
            before = gasleft();
            renderer.recordURI(id);
            used = before - gasleft();
            if (used > recordGas) recordGas = used;
        }

        console.log("deedURI gas, 96-byte title and 2,048-byte milestone:", deedGas);
        console.log("recordURI gas, 96-byte title and 2,048-byte milestone:", recordGas);
        assertLt(deedGas, 10_000_000, "an eth_call can afford the deed");
        assertLt(recordGas, 10_000_000, "an eth_call can afford the record");
    }

    function test_invalidUtf8TitleRendersAsText() public {
        Terms memory t = _terms();
        t.title = string(abi.encodePacked("Shipped on time ", bytes1(0xff), " really"));
        uint256 id = _create(t, 1 ether);
        (bytes memory json, bytes memory svg) = _assertText(registry.tokenURI(id * 2));
        assertEq(_titleLines(svg), "Shipped on time ?|really");
        vm.warp(t.deadline + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "not shipped");
        string memory record = records.tokenURI(id);
        vm.writeFile("./cache/render/record-invalid-utf8.txt", record);
        _save("invalid-utf8", record);
        (json, svg) = _assertText(record);
        assertEq(_titleLines(svg), "Shipped on time ?|really");
        _assertVerdict(svg, "NOT", "SHIPPED", Look.Struck);
        assertTrue(_contains(json, '"name":"Record of bond No. 000001: Shipped on time ? really"'));
    }

    function test_malformedUtf8BecomesQuestionMarks() public {
        // Overlong, overlong, surrogate, past U+10FFFF, U+FFFE, U+FFFF, a stray continuation
        // byte and a character cut short.
        bytes memory title = hex"61C0AF" hex"62E080AF" hex"63EDA080" hex"64F4908080" hex"65EFBFBE"
            hex"66EFBFBF" hex"6780" hex"68E697";
        Terms memory t = _terms();
        t.title = string(title);
        // And in the description: a four-byte overlong, a lead past F4, C1, FE and FF.
        t.milestone = string(
            abi.encodePacked(title, hex"69F08FBFBF", hex"6AF5808080", hex"6BC1BF", hex"6CFEFF")
        );
        uint256 id = _create(t, 1 ether);
        (bytes memory json, bytes memory svg) = _assertText(registry.tokenURI(id * 2));
        assertEq(_titleLines(svg), "a??b???c???d????efg?|h??", "the title in the image");
        assertTrue(
            _contains(json, '"name":"Bond No. 000001, creator side: a??b???c???d????efg?h??"')
        );
        assertTrue(
            _contains(json, '"description":"a??b???c???d????efg?h??i????j????k??l??"'),
            "the description"
        );
    }

    function test_wellFormedTextIsUnchanged() public {
        Terms memory t = _terms();
        t.title = unicode"Café 日本 🚀 ok";
        // The first and last character of every UTF-8 length, either side of the surrogates,
        // and U+FFFD, all of which must survive.
        bytes memory edges = hex"C280" hex"DFBF" hex"E0A080" hex"ED9FBF" hex"EE8080" hex"EFBFBD"
            hex"F0908080" hex"F48FBFBF";
        t.milestone = string(abi.encodePacked(unicode"Ships é, 日本 and 🚀 ", edges));
        uint256 id = _create(t, 1 ether);
        (bytes memory json, bytes memory svg) = _assertText(registry.tokenURI(id * 2));
        assertEq(_titleLines(svg), unicode"Café 日本 🚀 ok", "the title in the image");
        assertTrue(
            _contains(
                json,
                bytes(unicode"\"name\":\"Bond No. 000001, creator side: Café 日本 🚀 ok\"")
            )
        );
        assertTrue(_contains(json, abi.encodePacked('"description":"', t.milestone, '"')));
        _save("unicode", registry.tokenURI(id * 2));
        vm.prank(creator);
        registry.concede(id, "");
        (json, svg) = _assertText(records.tokenURI(id));
        assertEq(_titleLines(svg), unicode"Café 日本 🚀 ok", "the title on the record");
    }

    /// forge-config: default.fuzz.runs = 256
    function testFuzz_anyTitleRendersAsText(bytes memory raw) public {
        bytes memory title = new bytes(raw.length == 0 ? 1 : raw.length > 96 ? 96 : raw.length);
        for (uint256 i; i < title.length; ++i) {
            title[i] = i < raw.length ? raw[i] : bytes1("x");
        }
        Terms memory t = _terms();
        t.title = string(title);
        t.milestone = string(title);
        uint256 id = _create(t, 1 ether);
        _assertText(registry.tokenURI(id * 2));
        vm.prank(creator);
        registry.concede(id, "");
        _assertText(records.tokenURI(id));
    }
}
