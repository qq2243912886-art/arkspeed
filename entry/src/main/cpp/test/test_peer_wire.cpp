// peer wire / tracker compact peers / torrent 元数据测试（设计文档 §10.3.4）
#include <cstring>
#include <string>
#include <vector>

#include "../core/peer_wire.h"
#include "../core/tracker_resp.h"
#include "../core/torrent_meta.h"
#include "../core/bencode.h"
#include "../core/sha1.h"
#include "test_util.h"

namespace ark_test {

void testPeerWire() {
    std::printf("[test_peer_wire]\n");

    // TC-P01：握手构造
    std::string hs = ark::pw_build_handshake(std::string(40, '0'), "-AS0001-0123456789ab");
    CHECK_EQ(hs.size(), 68u, "TC-P01 handshake length");
    CHECK_TRUE(!hs.empty() && static_cast<uint8_t>(hs[0]) == 0x13, "TC-P01 pstrlen");
    CHECK_EQ(hs.substr(1, 19), "BitTorrent protocol", "TC-P01 protocol string");
    {
        ark::PwHandshake parsed;
        int rc = ark::pw_parse_handshake((const uint8_t*)hs.data(), hs.size(), parsed);
        CHECK_EQ(rc, ark::PW_OK, "TC-P02 handshake parse rc");
        CHECK_EQ_STR(parsed.infoHashHex, std::string(40, '0'), "TC-P02 infoHashHex roundtrip");
        CHECK_EQ_STR(parsed.peerId, "-AS0001-0123456789ab", "TC-P02 peerId roundtrip");
    }

    // TC-P03：协议串错误 → E_FORMAT
    {
        std::string bad = hs;
        bad[1] = 'X';
        ark::PwHandshake parsed;
        CHECK_EQ(ark::pw_parse_handshake((const uint8_t*)bad.data(), bad.size(), parsed),
                 ark::PW_ERR_FORMAT, "TC-P03 bad protocol");
        ark::PwHandshake parsed2;
        CHECK_EQ(ark::pw_parse_handshake((const uint8_t*)hs.data(), 30, parsed2),
                 ark::PW_ERR_NEED_MORE, "TC-P03b short handshake");
    }

    // TC-P04：十类消息构造，长度前缀 = 1 + payload
    {
        CHECK_TRUE(ark::pw_build_simple(ark::PW_MSG_CHOKE).size() == 5, "TC-P04 choke len");
        CHECK_TRUE(ark::pw_build_simple(ark::PW_MSG_UNCHOKE).size() == 5, "TC-P04 unchoke len");
        CHECK_TRUE(ark::pw_build_simple(ark::PW_MSG_INTERESTED).size() == 5, "TC-P04 interested len");
        CHECK_TRUE(ark::pw_build_simple(ark::PW_MSG_NOT_INTERESTED).size() == 5, "TC-P04 not_interested len");
        CHECK_TRUE(ark::pw_build_keepalive().size() == 4, "TC-P04 keepalive len");
        CHECK_TRUE(ark::pw_build_have(7).size() == 9, "TC-P04 have len");
        std::string bf = ark::pw_build_bitfield((const uint8_t*)"\xF0", 1);
        CHECK_TRUE(bf.size() == 7 && static_cast<uint8_t>(bf[4]) == ark::PW_MSG_BITFIELD, "TC-P04 bitfield");
        std::string cn = ark::pw_build_request(ark::PW_MSG_CANCEL, 1, 2, 3);
        CHECK_TRUE(cn.size() == 17 && static_cast<uint8_t>(cn[4]) == ark::PW_MSG_CANCEL, "TC-P04 cancel");
        std::string pc = ark::pw_build_piece(9, 10, (const uint8_t*)"DATA", 4);
        CHECK_TRUE(pc.size() == 17 && static_cast<uint8_t>(pc[4]) == ark::PW_MSG_PIECE, "TC-P04 piece");
    }

    // TC-P05：request 精确字节流
    {
        std::string req = ark::pw_build_request(ark::PW_MSG_REQUEST, 1, 16384, 16384);
        const uint8_t expect[] = {0x00, 0x00, 0x00, 0x0D, 0x06, 0x00, 0x00, 0x00, 0x01,
                                  0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x40, 0x00};
        CHECK_EQ(req.size(), 17u, "TC-P05 request len");
        CHECK_TRUE(std::memcmp(req.data(), expect, 17) == 0, "TC-P05 exact bytes");
    }

    // TC-P06：keepalone 解析
    {
        const uint8_t ka[] = {0x00, 0x00, 0x00, 0x00};
        std::vector<ark::PwMessage> msgs;
        size_t consumed = 0;
        bool needMore = false;
        CHECK_EQ(ark::pw_parse_messages(ka, 4, msgs, consumed, needMore), ark::PW_OK, "TC-P06 rc");
        CHECK_TRUE(msgs.size() == 1 && msgs[0].kind == ark::PW_MSG_KEEPALIVE && consumed == 4,
                   "TC-P06 keepalive");
    }

    // TC-P07：2 条消息 + 5 字节残尾
    {
        std::string stream;
        stream += ark::pw_build_simple(ark::PW_MSG_CHOKE);
        stream += ark::pw_build_have(3);
        stream += "\x00\x00\x00\x05\x07"; // 5 字节不完整残尾
        std::vector<ark::PwMessage> msgs;
        size_t consumed = 0;
        bool needMore = false;
        CHECK_EQ(ark::pw_parse_messages((const uint8_t*)stream.data(), stream.size(),
                                        msgs, consumed, needMore), ark::PW_OK, "TC-P07 rc");
        CHECK_TRUE(msgs.size() == 2, "TC-P07 two messages");
        CHECK_EQ(consumed, 10u, "TC-P07 consumed exact");
        CHECK_TRUE(needMore, "TC-P07 needMore");
    }

    // TC-P08：超长前缀 → E_LENGTH_LIMIT
    {
        const uint8_t over[] = {0x00, 0x1F, 0x00, 0x00}; // 0x001F0000 > 128 KiB
        std::vector<ark::PwMessage> msgs;
        size_t consumed = 0;
        bool needMore = false;
        CHECK_EQ(ark::pw_parse_messages(over, 4, msgs, consumed, needMore),
                 ark::PW_ERR_LENGTH_LIMIT, "TC-P08 length limit");
    }

    // TC-P09：compact IPv4 peers
    {
        const uint8_t peers[] = {0x7F, 0x00, 0x00, 0x01, 0x1F, 0x90}; // 127.0.0.1:8080
        std::vector<ark::TrackerPeerEndpoint> out;
        CHECK_EQ(ark::ark_parse_compact_peers(peers, 6, out), ark::TR_OK, "TC-P09 rc");
        CHECK_TRUE(out.size() == 1 && out[0].ip == "127.0.0.1" && out[0].port == 8080,
                   "TC-P09 endpoint");
    }

    // TC-P10：compact IPv6 peers（18 字节）
    {
        uint8_t peers[18] = {0};
        peers[0] = 0x20; peers[1] = 0x01;
        peers[16] = 0x00; peers[17] = 0x50; // port 80
        std::vector<ark::TrackerPeerEndpoint> out;
        CHECK_EQ(ark::ark_parse_compact_peers(peers, 18, out), ark::TR_OK, "TC-P10 rc");
        CHECK_TRUE(out.size() == 1 && out[0].port == 80 && out[0].ip.size() >= 32, "TC-P10 ipv6");
    }

    // TC-P11：非法长度 → E_LENGTH_LIMIT
    {
        const uint8_t bad[] = {0x01, 0x02, 0x03, 0x04, 0x05};
        std::vector<ark::TrackerPeerEndpoint> out;
        CHECK_EQ(ark::ark_parse_compact_peers(bad, 5, out), ark::TR_ERR_LENGTH_LIMIT, "TC-P11 bad len");
    }

    // TC-P12：构造最小种子并校验 info_hash 自洽
    {
        // info 字典原始字节
        std::string infoDict = "d4:name4:abcd12:piece lengthi16384e6:pieces20:AAAAAAAAAAAAAAAAAAAAAAe";
        // piece 字段实际 20 字节占位（B 构造）
        std::string pieceField(20, 'A');
        char buf[256];
        int n = std::snprintf(buf, sizeof(buf), "d4:infod4:name4:abcd12:piece lengthi16384e6:pieces20:%se",
                              pieceField.c_str());
        std::string torrent(buf, static_cast<size_t>(n));
        ark::TorrentMeta m = ark::ark_parse_torrent((const uint8_t*)torrent.data(), torrent.size());
        CHECK_EQ(m.errorCode, ark::TM_OK, "TC-P12 parse rc");
        // info_hash = SHA-1(info 字典原始字节)
        size_t infoStart = torrent.find("4:info") + 6;
        size_t infoEnd = torrent.size() - 1; // 末尾 'e' 属于顶层字典
        std::string expectHash = ark::sha1_hex(
            (const uint8_t*)torrent.data() + infoStart, infoEnd - infoStart);
        CHECK_EQ_STR(m.infoHashHex, expectHash, "TC-P12 info hash self-consistent");
        CHECK_TRUE(m.name == "abcd" && m.pieceLength == 16384 && m.pieceCount == 1, "TC-P12 meta");
        CHECK_TRUE(m.files.size() == 1 && m.files[0].length == 0, "TC-P12 single file");
    }

    // TC-P13：缺 info 字典 → E_NOT_FOUND
    {
        std::string bad = "d5:otheri1ee";
        ark::TorrentMeta m = ark::ark_parse_torrent((const uint8_t*)bad.data(), bad.size());
        CHECK_EQ(m.errorCode, ark::TM_ERR_NOT_FOUND, "TC-P13 missing info");
    }

    // 补充：完整 tracker 响应（bencode 根）解析
    {
        std::string resp = std::string("d8:intervali1800e5:peers6:") +
            std::string("\x7F\x00\x00\x01\x1F\x90", 6) + "e";
        ark::TrackerParsed parsed = ark::ark_parse_tracker_response(
            (const uint8_t*)resp.data(), resp.size());
        CHECK_EQ(parsed.errorCode, ark::TR_OK, "tracker bencode resp rc");
        CHECK_TRUE(parsed.interval == 1800 && parsed.peers.size() == 1 &&
                   parsed.peers[0].ip == "127.0.0.1", "tracker bencode resp fields");
    }
}

} // namespace ark_test