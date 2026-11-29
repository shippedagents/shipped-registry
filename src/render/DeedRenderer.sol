// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { Base64 } from "@openzeppelin/contracts/utils/Base64.sol";
import { Strings } from "@openzeppelin/contracts/utils/Strings.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {
    Deed, IDeedRenderer, IShippedDeeds, Ruling, Status, Terms
} from "../interfaces/IShipped.sol";

/// Draws deed tokens and records entirely on chain, as the label the app shows on a deed's page,
/// in the brand's black, white and gold (site/docs/BRAND.md).
///
/// A deed token says which side of the escrow it is, shows the terms, and carries the deed's
/// state as a small stamp. A record is the verdict itself, set across the middle of the card so
/// it reads from a thumbnail: a gold slab when the deed shipped; the word in solid white, with the
/// title struck through, when the promise was missed; the word as a white ring for the outcomes
/// in between. Everything a creator typed is made well-formed UTF-8 and escaped for SVG and for
/// JSON before it is written, so no title can leave a token's image or metadata unreadable.
///
/// Images carry no web fonts, so each face is named first and followed by the system faces that
/// set closest to it. Styling is written as presentation attributes on groups rather than a
/// stylesheet, because some wallets draw SVG without CSS.
///
/// A bond's number is counted from `FIRST_BOND`, so a network whose first bonds were tests numbers
/// its public bonds from 1, as the app does. A bond before it reads as a test.
contract DeedRenderer is IDeedRenderer {
    using Strings for uint256;

    IShippedDeeds public immutable REGISTRY;
    /// The registry's bond that is No. 1.
    uint256 public immutable FIRST_BOND;

    // The only colors drawn are the brand's black #050506, white #EDEBE6 and gold #DABA91,
    // written into the markup where they are used: a constant spliced between two pieces of
    // markup costs bytecode, and the contract has to stay under the size limit.
    string private constant SERIF = "Newsreader,Georgia,'Times New Roman',serif";
    string private constant SANS = "Geist,'Helvetica Neue',Helvetica,Arial,sans-serif";
    string private constant MONO = "'Geist Mono',ui-monospace,SFMono-Regular,Menlo,monospace";

    /// The mark in its 32-unit box, copied from site/components/brand/mark-geometry.ts: the
    /// frame (drawn even-odd), the band lines joined into one path, and the S.
    string private constant MARK_FRAME =
        "M12.370 2.363L26.388 2.363L22.181 10.013L30.423 10.013L19.630 29.637L5.612 29.637L9.819 21.987L1.577 21.987ZM12.666 2.863L25.543 2.863L21.335 10.513L29.577 10.513L19.334 29.137L6.457 29.137L10.665 21.487L2.423 21.487Z";
    string private constant MARK_LINES =
        "M10.552 6.188L13.588 6.188L13.313 6.688L10.277 6.688ZM8.448 10.013L11.485 10.013L11.210 10.513L8.173 10.513ZM6.345 13.838L9.381 13.838L9.106 14.338L6.070 14.338ZM24.997 13.838L28.034 13.838L27.759 14.338L24.722 14.338ZM4.241 17.662L7.278 17.662L7.003 18.162L3.966 18.162ZM22.894 17.662L25.930 17.662L25.655 18.162L22.619 18.162ZM20.790 21.487L23.827 21.487L23.552 21.987L20.515 21.987ZM18.687 25.312L21.723 25.312L21.448 25.812L18.412 25.812Z";
    string private constant MARK_S =
        "M13.303 6.188L24.285 6.188L21.906 10.513L15.616 10.513L13.787 13.838L25.283 13.838L18.697 25.812L7.715 25.812L10.094 21.487L16.384 21.487L18.213 18.162L6.717 18.162Z";

    /// How wide each printable ASCII character from "!" to "~" sets in the title face, in
    /// hundredths of an em: the wider of Newsreader Light and Georgia, which most wallets fall
    /// back to. Titles are broken by width, not by byte count, so a line of capitals does not
    /// run off the label and a line of narrow letters does not stop short.
    bytes32 private constant WIDTHS_0 =
        hex"222a413d524a16262630411b261b2f3e3c3c3c3c3c3c3c3c3c2020414141305d";
    bytes32 private constant WIDTHS_1 =
        hex"4842474c423c4c522734483d624e4f3d4f4739454d476448463f262f26414132";
    bytes32 private constant WIDTHS_2 =
        hex"33392f3a3123333b1e1e371d593c393a38292c233a395037382e2b262b410000";
    /// An ellipsis, in thousandths of an em.
    uint256 private constant ELLIPSIS = 810;

    constructor(IShippedDeeds registry, uint256 firstBond) {
        require(firstBond != 0);
        REGISTRY = registry;
        FIRST_BOND = firstBond;
    }

    /// Even token ids are the creator's side of a deed and odd ids the refund side, which belongs
    /// to the project's holders unless the deed names one address to refund.
    function deedURI(uint256 tokenId) external view returns (string memory) {
        uint256 deedId = tokenId / 2;
        bool creatorSide = tokenId % 2 == 0;
        Deed memory d = REGISTRY.getDeed(deedId);
        address refundTo = d.terms.refundTo;
        string memory side = creatorSide
            ? "creator side"
            : refundTo == address(0) ? "holder side" : "payout side";
        string memory meaning = creatorSide
            ? "RELEASED TO THE CREATOR ON DELIVERY"
            : string.concat(
                "PAID TO ", refundTo == address(0) ? "HOLDERS" : _short(refundTo), " IF NOT DELIVERED"
            );
        string memory state = _liveState(d);
        string memory svg = string.concat(
            _head(deedId, _caps(side), meaning, false),
            _title(d.terms.title, false),
            _fields(d, false),
            _stamp(_caps(state)),
            "</svg>"
        );
        string memory traits = string.concat(
            '{"trait_type":"Side","value":"',
            creatorSide ? "Creator side" : refundTo == address(0) ? "Holder side" : "Payout side",
            '"},{"trait_type":"State","value":"',
            state,
            '"},'
        );
        return _json(string.concat("Bond No. ", _number(deedId), ", ", side, ": "), d, svg, traits);
    }

    /// A record is as loud as its outcome: a delivery is a gold badge, a partial, voided or
    /// unruled deed a white ring, and a promise missed (not shipped, conceded or expired) the word
    /// in solid white with the title struck through.
    function recordURI(uint256 deedId) external view returns (string memory) {
        Deed memory d = REGISTRY.getDeed(deedId);
        string memory outcome = _outcome(d);
        Ruling r = d.ruling;
        bool shipped = r == Ruling.Accepted || r == Ruling.CheckMet;
        bool between = r == Ruling.Partial || r == Ruling.Invalid
            || (r == Ruling.Default && d.remainderBps != 0);
        string memory svg = string.concat(
            _head(deedId, "RECORD", _outcomeLine(d), true),
            _title(d.terms.title, !shipped && !between),
            _fields(d, true),
            _verdict(bytes(_caps(outcome)), shipped, between),
            "</svg>"
        );
        string memory traits = string.concat('{"trait_type":"State","value":"', outcome, '"},');
        return _json(string.concat("Record of bond No. ", _number(deedId), ": "), d, svg, traits);
    }

    function _json(string memory prefix, Deed memory d, string memory svg, string memory traits)
        private
        view
        returns (string memory)
    {
        Terms memory t = d.terms;
        string memory attributes = string.concat(
            string.concat(
                "[",
                traits,
                '{"trait_type":"Asset","value":"',
                _jsonEscape(_symbol(t.asset)),
                '"},{"trait_type":"Bond","value":"',
                _amount(d.balance, _decimals(t.asset))
            ),
            string.concat(
                '"},{"display_type":"date","trait_type":"Due","value":',
                uint256(t.deadline).toString(),
                '},{"trait_type":"Verifier","value":"',
                t.verifier == address(0)
                    ? "On-chain check"
                    : Strings.toChecksumHexString(t.verifier),
                '"}]'
            )
        );
        bytes memory body = abi.encodePacked(
            '{"name":"',
            _jsonEscape(string.concat(prefix, t.title)),
            '","description":"',
            _jsonEscape(t.milestone),
            '","image":"data:image/svg+xml;base64,',
            Base64.encode(bytes(svg)),
            '","attributes":',
            attributes,
            "}"
        );
        return string.concat("data:application/json;base64,", Base64.encode(body));
    }

    /// The card, its rules, the lockup and number, and the band: what this token is on the left,
    /// what it means on the right. A record keeps the band between the title and its fields for
    /// the verdict and sets the fields closer, down to the foot of the card.
    function _head(uint256 deedId, string memory left, string memory right, bool record)
        private
        view
        returns (string memory)
    {
        string memory card = string.concat(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 600 800" width="600" height="800"><rect width="600" height="800" fill="#050506"/><g fill="none" stroke="#EDEBE6"><rect x="24.5" y="24.5" width="551" height="751" rx="10" stroke-opacity=".32"/><path d="M25 100.5H575M25 142.5H575" stroke-opacity=".14"/><path d="M25 320.5H575',
            record
                ? "M25 552.5H575M25 608.5H575M25 664.5H575M25 720.5H575"
                : "M25 400.5H575M25 480.5H575M25 560.5H575M25 640.5H575",
            '" stroke-opacity=".32"/></g>'
        );
        string memory lockup = string.concat(
            '<g transform="translate(52 46) scale(.875)" fill="#EDEBE6"><path fill-rule="evenodd" d="',
            MARK_FRAME,
            '"/><path d="',
            MARK_LINES,
            '"/><path fill="#DABA91" d="',
            MARK_S,
            '"/></g><text x="90" y="68" font-family="',
            SANS,
            '" font-size="24" font-weight="500" letter-spacing="-.8" fill="#EDEBE6">Shipped</text>'
        );
        string memory band = string.concat(
            '<g font-family="',
            MONO,
            '" font-weight="500" fill="#EDEBE6"><text x="548" y="65" text-anchor="end" font-size="14" letter-spacing="1.1">BOND No. ',
            _number(deedId),
            '</text><text x="52" y="126" font-size="12" letter-spacing="1">',
            left,
            '</text><text x="548" y="126" text-anchor="end" font-size="12" letter-spacing="1" fill-opacity=".7">',
            right,
            "</text></g>"
        );
        return string.concat(card, lockup, band);
    }

    /// The title in up to four lines, as large as it fits: two lines at 48, three at 38, four at
    /// 31. A title too long for four lines ends in an ellipsis; the metadata keeps all of it. A
    /// missed promise is dimmed and struck through, two rules to a line, each as long as its line.
    function _title(string memory title, bool struck) private pure returns (string memory) {
        bytes memory text = _wellFormed(bytes(title));
        uint256 size = 48;
        (string[] memory lines, bool whole) = _lines(text, 10_100, 2);
        if (!whole) {
            size = 38;
            (lines, whole) = _lines(text, 12_800, 3);
        }
        if (!whole) {
            size = 31;
            (lines,) = _lines(text, 15_700, 4);
        }
        // Every size puts its first line's capitals at the same height.
        uint256 y = size == 48 ? 202 : size == 38 ? 195 : 190;
        string memory out = string.concat(
            '<g font-family="',
            SERIF,
            '" font-size="',
            size.toString(),
            '" font-weight="300" letter-spacing="',
            size == 48 ? "-1" : size == 38 ? "-.8" : "-.6",
            struck ? '" fill="#EDEBE6" fill-opacity=".5">' : '" fill="#EDEBE6">'
        );
        string memory strike;
        for (uint256 i; i < lines.length && bytes(lines[i]).length != 0; ++i) {
            uint256 baseline = y + i * (size + 4);
            out = string.concat(
                out, '<text x="52" y="', baseline.toString(), '">', _xmlEscape(lines[i]), "</text>"
            );
            if (struck) strike = string.concat(strike, _strike(bytes(lines[i]), baseline, size));
        }
        out = string.concat(out, "</g>");
        if (!struck) return out;
        return string.concat(
            out,
            '<path d="',
            strike,
            '" stroke="#EDEBE6" stroke-width="',
            ((size + 4) / 10).toString(),
            '"/>'
        );
    }

    /// Two rules through one line of the title, across its upper and lower x-height, from just
    /// before the line to just past its measured end.
    function _strike(bytes memory line, uint256 baseline, uint256 size)
        private
        pure
        returns (string memory)
    {
        string memory run =
            string.concat("h", (_width(line, 0, line.length) * size / 1000 + 16).toString());
        return string.concat(
            "M44 ",
            (baseline - size * 365 / 1000).toString(),
            run,
            "M44 ",
            (baseline - size * 177 / 1000).toString(),
            run
        );
    }

    /// The grid under the title. Both kinds share the first three rows; a deed token ends on what
    /// happens if nobody rules, a record on the split it settled at and when. A deed token's rows
    /// are 80 high from the title down; a record's are 56, at the foot of the card.
    function _fields(Deed memory d, bool record) private view returns (string memory) {
        Terms memory t = d.terms;
        string memory escrow = _escrow(d);
        uint256 y = record ? 571 : 350;
        uint256 step = record ? 56 : 80;
        string memory cells = string.concat(
            _cell(52, y, record ? "BOND SETTLED" : "BOND", escrow, bytes(escrow).length <= 18),
            _cell(328, y, "DUE", _date(t.deadline), false),
            _cell(
                52,
                y + step,
                "VERIFIER",
                t.verifier == address(0) ? "On-chain check" : _short(t.verifier),
                false
            ),
            _cell(328, y + step, "CREATOR", _short(d.creator), false)
        );
        cells = string.concat(
            cells,
            _cell(
                52,
                y + 2 * step,
                "PROJECT",
                t.project == address(0) ? "None" : _short(t.project),
                false
            ),
            _cell(328, y + 2 * step, "OPENED", _date(d.createdAt), false)
        );
        return string.concat(
            '<g font-family="',
            MONO,
            '" fill="#EDEBE6">',
            cells,
            record ? _settlement(d, y + 3 * step) : _silence(t),
            '</g><path d="M300.5 ',
            record ? "553V775" : "321V560",
            '" stroke="#EDEBE6" stroke-opacity=".32"/>'
        );
    }

    function _settlement(Deed memory d, uint256 y) private pure returns (string memory) {
        return string.concat(
            _cell(52, y, "SPLIT", string.concat(_percent(d.remainderBps), " to creator"), false),
            _cell(328, y, "SETTLED", _date(d.settledAt), false)
        );
    }

    /// One field of the grid: a caption in faint capitals on the baseline `y` and its value 28
    /// below.
    function _cell(uint256 x, uint256 y, string memory label, string memory value, bool large)
        private
        pure
        returns (string memory)
    {
        string memory left = x.toString();
        return string.concat(
            string.concat(
                '<text x="',
                left,
                '" y="',
                y.toString(),
                '" font-size="11" letter-spacing=".9" fill-opacity=".6">',
                label
            ),
            string.concat(
                '</text><text x="',
                left,
                '" y="',
                (y + 28).toString(),
                large ? '" font-size="19" font-weight="500">' : '" font-size="16" font-weight="500">',
                value,
                "</text>"
            )
        );
    }

    /// A deed token's state as a white outlined stamp, sheared at the mark's slant like the
    /// app's (skewX(-28.8deg), a shear of 0.55) with its word set upright inside. The box is
    /// sheared about its middle, so its top edge leans right and its bottom left by `lean` each,
    /// and its top right corner meets the grid's right margin. It is sized from the word, which is
    /// set in a monospace face; the extra point to the right of the word's center offsets the
    /// tracking a renderer adds after the last letter.
    function _stamp(string memory word) private pure returns (string memory) {
        uint256 n = bytes(word).length;
        uint256 size = n > 9 ? 20 : 24;
        uint256 height = size * 22 / 10;
        uint256 lean = height * 55 / 200;
        uint256 left = 548 - lean - (n * size * 69 / 100 + size * 24 / 10);
        uint256 spacing = size * 9 / 10;
        string memory box = string.concat(
            '<path d="M',
            (left + lean).toString(),
            " ",
            (744 - height).toString(),
            "H548L",
            (548 - 2 * lean).toString(),
            " 744H",
            (left - lean).toString(),
            'Z" fill="none" stroke="#EDEBE6" stroke-width="1.5"/>'
        );
        return string.concat(
            box,
            string.concat(
                '<text x="',
                ((left + 548 - lean) / 2 + 1).toString(),
                '" y="',
                (744 - height / 2 + size * 35 / 100).toString(),
                '" text-anchor="middle" font-family="',
                MONO,
                '" font-size="',
                size.toString()
            ),
            string.concat(
                '" font-weight="500" letter-spacing="',
                (spacing / 10).toString(),
                ".",
                (spacing % 10).toString(),
                '" fill="#EDEBE6">',
                word,
                "</text>"
            )
        );
    }

    /// A record's outcome across the band between its title and its fields, centered on y 436,
    /// set in the interface face at its heaviest and sheared at the mark's slant about its
    /// baseline. It is sized from its longest line, as large as the band's width allows and no
    /// larger than 112: a shipped deed's word is black on a gold slab sheared the same way, an
    /// outcome in between a white ring, a missed promise solid white. "NOT SHIPPED" takes two
    /// lines.
    function _verdict(bytes memory word, bool shipped, bool between)
        private
        pure
        returns (string memory)
    {
        uint256 space;
        while (space < word.length && word[space] != " ") ++space;
        uint256 longest = word.length > 2 * space + 1 ? word.length - space - 1 : space;
        // A bold capital sets about 0.7 of an em, and the shear carries the capitals' tops right
        // by 0.39 of an em, which counts as width too.
        uint256 size = (shipped ? 38_000 : 46_600) / (longest * 70 + 39);
        if (size > 112) size = 112;
        return string.concat(
            shipped
                ? '<path d="M140 356H548L460 516H52Z" fill="#DABA91"/><g fill="#050506'
                : between ? '<g fill="none" stroke="#EDEBE6" stroke-width="3' : '<g fill="#EDEBE6',
            '" text-anchor="middle" font-family="',
            SANS,
            '" font-size="',
            size.toString(),
            '" font-weight="800">',
            space == word.length
                ? _verdictLine(size, 436 + size * 358 / 1000, word)
                : _verdictLines(size, word, space),
            "</g>"
        );
    }

    /// Two lines either side of the band's middle, split at the space.
    function _verdictLines(uint256 size, bytes memory word, uint256 space)
        private
        pure
        returns (string memory)
    {
        uint256 y = 436 - size * 79 / 1000;
        return string.concat(
            _verdictLine(size, y, _slice(word, 0, space)),
            _verdictLine(size, y + size * 876 / 1000, _slice(word, space + 1, word.length))
        );
    }

    /// One line of the verdict, sheared about its baseline and moved left by half of what the
    /// shear adds, so it sits centered.
    function _verdictLine(uint256 size, uint256 y, bytes memory text)
        private
        pure
        returns (string memory)
    {
        return string.concat(
            '<text transform="translate(',
            (300 - size * 197 / 1000).toString(),
            " ",
            y.toString(),
            ') skewX(-28.8)">',
            string(text),
            "</text>"
        );
    }


    /// Where a deed that is not settled stands, in the words the app stamps it with. A ruling is
    /// in review while its appeal window is open, and an appeal is with the panel while the
    /// panel's window is; once that window closes the deed is ruled and waits only to be
    /// finalized. A deed past its deadline with no ruling yet is due.
    function _liveState(Deed memory d) private view returns (string memory) {
        if (d.status == Status.Settled) return "Settled";
        if (d.status == Status.Appealed) {
            return block.timestamp > uint256(d.appealedAt) + d.terms.panelWindow ? "Ruled" : "Appealed";
        }
        if (d.status == Status.Ruled) {
            return block.timestamp > uint256(d.ruledAt) + d.terms.appealWindow ? "Ruled" : "In review";
        }
        if (block.timestamp > d.terms.deadline) return "Due";
        return "Open";
    }

    /// The outcome, as the app stamps it. Silence is never delivery: a deed that released
    /// anything to its creator without a ruling is unruled, not shipped.
    function _outcome(Deed memory d) private pure returns (string memory) {
        Ruling r = d.ruling;
        if (r == Ruling.Accepted || r == Ruling.CheckMet) return "Shipped";
        if (r == Ruling.Partial) return "Partial";
        if (r == Ruling.Invalid) return "Void";
        if (r == Ruling.Conceded) return "Conceded";
        if (r == Ruling.Default) return d.remainderBps == 0 ? "Expired" : "Unruled";
        return "Not shipped";
    }

    /// The record's band, written in capitals rather than capitalized, so a named address keeps
    /// its checksum case as it does on the token's band.
    function _outcomeLine(Deed memory d) private pure returns (string memory) {
        Ruling r = d.ruling;
        if (r == Ruling.CheckMet) return "PROVEN ON CHAIN";
        if (r == Ruling.Accepted) {
            return d.overturned ? "ACCEPTED ON APPEAL" : "ACCEPTED BY THE VERIFIER";
        }
        if (r == Ruling.Partial) {
            return d.overturned ? "PARTIAL DELIVERY, ON APPEAL" : "PARTIAL DELIVERY";
        }
        if (r == Ruling.Rejected) {
            return d.overturned ? "REJECTED ON APPEAL" : "REJECTED BY THE VERIFIER";
        }
        if (r == Ruling.Conceded) return "CONCEDED BY THE CREATOR";
        if (r == Ruling.Invalid) return "MILESTONE VOIDED";
        if (d.remainderBps != 0) return "NO RULING, RELEASED TO THE CREATOR";
        address payee = d.terms.refundTo;
        return string.concat("NO RULING, PAID TO ", payee == address(0) ? "HOLDERS" : _short(payee));
    }

    /// The full-width row on a deed token: what happens if nobody rules in time, fixed when the
    /// deed was opened, set in the interface face like the app.
    function _silence(Terms memory t) private pure returns (string memory) {
        uint256 bps = t.defaultRemainderBps;
        string memory refunded = t.refundTo == address(0) ? "holders" : _short(t.refundTo);
        string memory value = bps >= 10_000
            ? "Released to the creator"
            : bps == 0
                ? string.concat("Paid to ", refunded)
                : string.concat(
                    _percent(bps), " to the creator, ", _percent(10_000 - bps), " to ", refunded
                );
        return string.concat(
            '<text x="52" y="590" font-size="11" letter-spacing=".9" fill-opacity=".6">IF NOBODY RULES</text><text x="52" y="618" font-family="',
            SANS,
            '" font-size="16" font-weight="500">',
            value,
            "</text>"
        );
    }

    /// The escrow for the image. Escaped whole: a balance too small to show starts with "<".
    function _escrow(Deed memory d) private view returns (string memory) {
        address asset = d.terms.asset;
        return _xmlEscape(string.concat(_amount(d.balance, _decimals(asset)), " ", _symbol(asset)));
    }

    function _symbol(address asset) private view returns (string memory) {
        try IERC20Metadata(asset).symbol() returns (string memory s) {
            return bytes(s).length == 0 || bytes(s).length > 16 ? "TOKEN" : s;
        } catch {
            return "TOKEN";
        }
    }

    function _decimals(address asset) private view returns (uint8) {
        try IERC20Metadata(asset).decimals() returns (uint8 dec) {
            return dec > 36 ? 18 : dec;
        } catch {
            return 18;
        }
    }

    /// An amount as the app prints it: grouped in thousands and cut, not rounded, to two
    /// decimals for an asset with six or fewer and four for the rest, trailing zeros trimmed.
    /// A balance too small to show reads as less than the smallest step.
    function _amount(uint256 value, uint8 decimals) private pure returns (string memory) {
        uint256 places = decimals <= 6 ? 2 : 4;
        if (places > decimals) places = decimals;
        uint256 unit = 10 ** uint256(decimals);
        uint256 whole = value / unit;
        uint256 fraction = (value % unit) / 10 ** (uint256(decimals) - places);
        if (whole == 0 && fraction == 0 && value != 0) {
            return places == 4 ? "< 0.0001" : places == 2 ? "< 0.01" : "< 0.1";
        }
        string memory grouped = _grouped(whole);
        if (fraction == 0) return grouped;
        bytes memory digits = bytes(fraction.toString());
        bytes memory padded = new bytes(places);
        uint256 offset = places - digits.length;
        for (uint256 i; i < places; ++i) {
            padded[i] = i < offset ? bytes1("0") : digits[i - offset];
        }
        uint256 end = places;
        while (padded[end - 1] == "0") --end;
        return string.concat(grouped, ".", string(_slice(padded, 0, end)));
    }

    function _grouped(uint256 value) private pure returns (string memory) {
        bytes memory digits = bytes(value.toString());
        uint256 n = digits.length;
        bytes memory out = new bytes(n + (n - 1) / 3);
        uint256 j = out.length;
        for (uint256 i = n; i > 0; --i) {
            if (i != n && (n - i) % 3 == 0) out[--j] = ",";
            out[--j] = digits[i - 1];
        }
        return string(out);
    }

    /// Basis points as a percentage with up to two decimals: 6250 is "62.5%".
    function _percent(uint256 bps) private pure returns (string memory) {
        uint256 cents = bps % 100;
        string memory whole = (bps / 100).toString();
        if (cents == 0) return string.concat(whole, "%");
        return string.concat(
            whole, ".", cents % 10 == 0 ? (cents / 10).toString() : _two(cents), "%"
        );
    }

    function _number(uint256 deedId) private view returns (string memory) {
        if (deedId < FIRST_BOND) return "TEST";
        bytes memory digits = bytes((deedId - FIRST_BOND + 1).toString());
        if (digits.length >= 6) return string(digits);
        bytes memory out = new bytes(6);
        uint256 offset = 6 - digits.length;
        for (uint256 i; i < 6; ++i) {
            out[i] = i < offset ? bytes1("0") : digits[i - offset];
        }
        return string(out);
    }

    /// An address as the app shortens it: checksummed, the first four and last four digits.
    function _short(address account) private pure returns (string memory) {
        bytes memory full = bytes(Strings.toChecksumHexString(account));
        return string.concat(
            string(_slice(full, 0, 6)), unicode"…", string(_slice(full, 38, 42))
        );
    }

    /// Unix seconds as YYYY-MM-DD HH:MM UTC, by Howard Hinnant's `civil_from_days`.
    function _date(uint256 ts) private pure returns (string memory) {
        uint256 z = ts / 86_400 + 719_468;
        uint256 era = z / 146_097;
        uint256 doe = z - era * 146_097;
        uint256 yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
        uint256 doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        uint256 mp = (5 * doy + 2) / 153;
        uint256 day = doy - (153 * mp + 2) / 5 + 1;
        uint256 month = mp < 10 ? mp + 3 : mp - 9;
        uint256 year = yoe + era * 400 + (month <= 2 ? 1 : 0);
        uint256 secs = ts % 86_400;
        string memory ymd = string.concat(year.toString(), "-", _two(month), "-", _two(day));
        return string.concat(ymd, " ", _two(secs / 3_600), ":", _two((secs % 3_600) / 60), " UTC");
    }

    function _two(uint256 v) private pure returns (string memory) {
        return v < 10 ? string.concat("0", v.toString()) : v.toString();
    }

    /// ASCII letters in capitals, for the band and stamp words this contract writes itself.
    function _caps(string memory text) private pure returns (string memory) {
        bytes memory out = bytes(text);
        bytes memory caps = new bytes(out.length);
        for (uint256 i; i < out.length; ++i) {
            bytes1 c = out[i];
            caps[i] = c >= "a" && c <= "z" ? bytes1(uint8(c) - 32) : c;
        }
        return string(caps);
    }

    /// Breaks well-formed text into at most `most` lines no wider than `budget`, in thousandths
    /// of an em: at a space where one is in reach, inside a word only when the word alone is
    /// wider than a line. If the text runs past the last line, that line is cut at a character
    /// and ends in an ellipsis, and `whole` is false.
    function _lines(bytes memory b, uint256 budget, uint256 most)
        private
        pure
        returns (string[] memory lines, bool whole)
    {
        lines = new string[](most);
        uint256 start = _skipBlank(b, 0);
        bool cut;
        for (uint256 n; n < most && start < b.length; ++n) {
            cut = n + 1 == most && _width(b, start, b.length) > budget;
            (uint256 end, uint256 next) = _fit(b, start, cut ? budget - ELLIPSIS : budget, cut);
            lines[n] = cut
                ? string.concat(string(_slice(b, start, end)), unicode"…")
                : string(_slice(b, start, end));
            start = next;
        }
        whole = !cut && start >= b.length;
    }

    /// Where the line from `start` ends, with trailing blanks dropped, and where the next begins.
    function _fit(bytes memory b, uint256 start, uint256 limit, bool cut)
        private
        pure
        returns (uint256 end, uint256 next)
    {
        uint256 i = start;
        uint256 width;
        uint256 blank;
        while (i < b.length) {
            uint256 w = _em(b[i]);
            if (width + w > limit && i > start) break;
            if (uint8(b[i]) <= 0x20) blank = i;
            width += w;
            i += _charBytes(b[i]);
        }
        end = i;
        if (!cut && i < b.length && uint8(b[i]) > 0x20 && blank > start) end = blank;
        next = _skipBlank(b, end);
        while (end > start && uint8(b[end - 1]) <= 0x20) --end;
    }

    function _width(bytes memory b, uint256 i, uint256 end) private pure returns (uint256 width) {
        while (i < end) {
            width += _em(b[i]);
            i += _charBytes(b[i]);
        }
    }

    /// The width of the character a byte starts, in thousandths of an em. Outside ASCII the
    /// width is judged from the encoded length: two bytes for accented and Cyrillic letters,
    /// three for CJK, four for emoji.
    function _em(bytes1 c) private pure returns (uint256) {
        uint8 x = uint8(c);
        if (x >= 0xF0) return 1_050;
        if (x >= 0xE0) return 1_000;
        if (x >= 0x80) return 700;
        if (x <= 0x20 || x == 0x7F) return 250;
        uint256 k = x - 0x21;
        bytes32 table = k < 32 ? WIDTHS_0 : k < 64 ? WIDTHS_1 : WIDTHS_2;
        return uint256(uint8(table[k % 32])) * 10;
    }

    function _charBytes(bytes1 c) private pure returns (uint256) {
        uint8 x = uint8(c);
        return x < 0x80 ? 1 : x < 0xE0 ? 2 : x < 0xF0 ? 3 : 4;
    }

    /// Spaces and control characters, which the escapers turn into spaces, count as blanks.
    function _skipBlank(bytes memory b, uint256 i) private pure returns (uint256) {
        while (i < b.length && uint8(b[i]) <= 0x20) ++i;
        return i;
    }

    function _slice(bytes memory b, uint256 start, uint256 end) private pure returns (bytes memory out) {
        out = new bytes(end - start);
        for (uint256 i; i < end - start; ++i) {
            out[i] = b[start + i];
        }
    }

    /// Escapes for SVG text in one pass into a buffer sized first, so cost grows with length,
    /// not with its square. Control characters become spaces.
    function _xmlEscape(string memory text) private pure returns (string memory) {
        bytes memory b = _wellFormed(bytes(text));
        uint256 size;
        for (uint256 i; i < b.length; ++i) {
            bytes1 c = b[i];
            if (c == "&") size += 5;
            else if (c == "<" || c == ">") size += 4;
            else if (c == '"' || c == "'") size += 6;
            else size += 1;
        }
        bytes memory out = new bytes(size);
        uint256 j;
        for (uint256 i; i < b.length; ++i) {
            bytes1 c = b[i];
            if (c == "&") j = _put(out, j, "&amp;");
            else if (c == "<") j = _put(out, j, "&lt;");
            else if (c == ">") j = _put(out, j, "&gt;");
            else if (c == '"') j = _put(out, j, "&quot;");
            else if (c == "'") j = _put(out, j, "&apos;");
            else out[j++] = uint8(c) < 0x20 ? bytes1(" ") : c;
        }
        return string(out);
    }

    /// Escapes for a JSON string the same way: quotes, backslashes and every control character.
    function _jsonEscape(string memory text) private pure returns (string memory) {
        bytes memory b = _wellFormed(bytes(text));
        uint256 size;
        for (uint256 i; i < b.length; ++i) {
            bytes1 c = b[i];
            if (c == '"' || c == "\\" || c == "\n") size += 2;
            else if (uint8(c) < 0x20) size += 6;
            else size += 1;
        }
        bytes memory out = new bytes(size);
        bytes16 hexDigits = "0123456789abcdef";
        uint256 j;
        for (uint256 i; i < b.length; ++i) {
            bytes1 c = b[i];
            if (c == '"') {
                j = _put(out, j, '\\"');
            } else if (c == "\\") {
                j = _put(out, j, "\\\\");
            } else if (c == "\n") {
                j = _put(out, j, "\\n");
            } else if (uint8(c) < 0x20) {
                j = _put(out, j, "\\u00");
                out[j++] = hexDigits[uint8(c) >> 4];
                out[j++] = hexDigits[uint8(c) & 0x0f];
            } else {
                out[j++] = c;
            }
        }
        return string(out);
    }

    /// The text as well-formed UTF-8 that XML accepts. A byte that does not start or continue a
    /// well-formed character becomes "?", and U+FFFE and U+FFFF are dropped. Parsers refuse the
    /// whole document over one bad byte, so without this a single byte in a title could keep a
    /// record's stamp out of every wallet. Well-formed text comes back unchanged.
    function _wellFormed(bytes memory b) private pure returns (bytes memory) {
        bytes memory out = new bytes(b.length);
        uint256 j;
        uint256 i;
        while (i < b.length) {
            uint256 n = _charLength(b, i);
            if (n == 0) {
                out[j++] = "?";
                ++i;
            } else if (
                n == 3 && uint8(b[i]) == 0xEF && uint8(b[i + 1]) == 0xBF && uint8(b[i + 2]) >= 0xBE
            ) {
                i += 3;
            } else {
                for (uint256 end = i + n; i < end; ++i) {
                    out[j++] = b[i];
                }
            }
        }
        return j == b.length ? out : _slice(out, 0, j);
    }

    /// How many bytes the UTF-8 character at `i` takes, or 0 if none starts there. Well-formed
    /// as RFC 3629 defines it: no overlong forms, no surrogates (U+D800 to U+DFFF), nothing past
    /// U+10FFFF and nothing cut short.
    function _charLength(bytes memory b, uint256 i) private pure returns (uint256 n) {
        uint8 lead = uint8(b[i]);
        if (lead < 0x80) return 1;
        uint8 low = 0x80;
        uint8 high = 0xBF;
        if (lead >= 0xC2 && lead <= 0xDF) {
            n = 2;
        } else if (lead >= 0xE0 && lead <= 0xEF) {
            n = 3;
            if (lead == 0xE0) low = 0xA0;
            else if (lead == 0xED) high = 0x9F;
        } else if (lead >= 0xF0 && lead <= 0xF4) {
            n = 4;
            if (lead == 0xF0) low = 0x90;
            else if (lead == 0xF4) high = 0x8F;
        } else {
            return 0;
        }
        if (i + n > b.length) return 0;
        uint8 second = uint8(b[i + 1]);
        if (second < low || second > high) return 0;
        for (uint256 k = 2; k < n; ++k) {
            if ((uint8(b[i + k]) & 0xC0) != 0x80) return 0;
        }
    }

    function _put(bytes memory out, uint256 pos, bytes memory piece) private pure returns (uint256) {
        for (uint256 k; k < piece.length; ++k) {
            out[pos + k] = piece[k];
        }
        return pos + piece.length;
    }
}
