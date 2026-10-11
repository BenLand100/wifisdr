#include "SoapyWiFiSDR.hpp"
#include <SoapySDR/Formats.hpp>
#include <SoapySDR/Time.hpp>
#include <sys/socket.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <unistd.h>
#include <fcntl.h>
#include <cstring>
#include <cmath>
#include <iostream>

#define RTL_TCP_MAGIC 0x304C5452 /* "RTL0" */

typedef struct __attribute__((packed)) {
    char magic[4];
    uint32_t tuner_type;
    uint32_t tuner_gain_count;
} rtl_tcp_dongle_info_t;

typedef struct __attribute__((packed)) {
    uint8_t cmd;
    uint32_t param;
} rtl_tcp_cmd_packet_t;

SoapyWiFiSDR::SoapyWiFiSDR(const SoapySDR::Kwargs &args) :
    _host("192.168.1.215"),
    _port(1234),
    _data_sock(-1),
    _format(SOAPY_SDR_CF32),
    _freq_hz(2412000000.0),
    _sample_rate(20000000.0),
    _gain_db(15.0),
    _agc_mode(false),
    _bandwidth(20000000.0),
    _rx_buffer_offset(0),
    _rx_buffer_valid(0)
{
    const char *env_ip = getenv("WIFISDR_IP");
    if (env_ip) _host = env_ip;
    if (args.count("host") != 0) _host = args.at("host");
    if (args.count("addr") != 0) _host = args.at("addr");
    if (args.count("port") != 0) _port = std::stoi(args.at("port"));

    _rx_buffer.resize(256 * 1024);
    SoapySDR_logf(SOAPY_SDR_INFO, "Initialized WiFiSDR Device (Target: %s:%d)", _host.c_str(), _port);
}

SoapyWiFiSDR::~SoapyWiFiSDR(void)
{
    disconnectServer();
}

SoapySDR::Kwargs SoapyWiFiSDR::getHardwareInfo(void) const
{
    SoapySDR::Kwargs info;
    info["frontend"] = "ESP32-S3 Direct RF + Zynq-7000 FPGA";
    info["host"] = _host;
    info["port"] = std::to_string(_port);
    info["architecture"] = "WiFiSDR Dual-Core 240MHz + 120MHz AXI DMA";
    return info;
}

size_t SoapyWiFiSDR::getNumChannels(const int dir) const
{
    return (dir == SOAPY_SDR_RX) ? 1 : 0;
}

std::vector<std::string> SoapyWiFiSDR::listAntennas(const int direction, const size_t channel) const
{
    std::vector<std::string> ants;
    if (direction == SOAPY_SDR_RX) ants.push_back("RX");
    return ants;
}

void SoapyWiFiSDR::setAntenna(const int direction, const size_t channel, const std::string &name)
{
    (void)direction; (void)channel; (void)name;
}

std::string SoapyWiFiSDR::getAntenna(const int direction, const size_t channel) const
{
    return "RX";
}

std::vector<std::string> SoapyWiFiSDR::listGains(const int direction, const size_t channel) const
{
    std::vector<std::string> gains;
    if (direction == SOAPY_SDR_RX) {
        gains.push_back("LNA");
        gains.push_back("VGA");
    }
    return gains;
}

void SoapyWiFiSDR::setGainMode(const int direction, const size_t channel, const bool automatic)
{
    if (direction != SOAPY_SDR_RX) return;
    _agc_mode = automatic;
    sendServerCmd(0x08, automatic ? 1 : 0);
}

bool SoapyWiFiSDR::getGainMode(const int direction, const size_t channel) const
{
    return _agc_mode;
}

void SoapyWiFiSDR::setGain(const int direction, const size_t channel, const double value)
{
    setGain(direction, channel, "LNA", value);
}

void SoapyWiFiSDR::setGain(const int direction, const size_t channel, const std::string &name, const double value)
{
    if (direction != SOAPY_SDR_RX) return;
    _gain_db = value;
    uint32_t tenth_db = (uint32_t)(value * 10.0);
    sendServerCmd(0x04, tenth_db);
}

double SoapyWiFiSDR::getGain(const int direction, const size_t channel, const std::string &name) const
{
    return _gain_db;
}

SoapySDR::Range SoapyWiFiSDR::getGainRange(const int direction, const size_t channel, const std::string &name) const
{
    return SoapySDR::Range(0.0, 30.0, 1.0);
}

void SoapyWiFiSDR::setFrequency(const int direction, const size_t channel, const std::string &name, const double frequency, const SoapySDR::Kwargs &args)
{
    if (direction != SOAPY_SDR_RX) return;
    _freq_hz = frequency;
    sendServerCmd(0x01, (uint32_t)frequency);
}

double SoapyWiFiSDR::getFrequency(const int direction, const size_t channel, const std::string &name) const
{
    return _freq_hz;
}

std::vector<std::string> SoapyWiFiSDR::listFrequencies(const int direction, const size_t channel) const
{
    std::vector<std::string> names;
    if (direction == SOAPY_SDR_RX) names.push_back("RF");
    return names;
}

SoapySDR::RangeList SoapyWiFiSDR::getFrequencyRange(const int direction, const size_t channel, const std::string &name) const
{
    SoapySDR::RangeList ranges;
    ranges.push_back(SoapySDR::Range(2400000000.0, 2500000000.0, 1000000.0));
    return ranges;
}

void SoapyWiFiSDR::setSampleRate(const int direction, const size_t channel, const double rate)
{
    if (direction != SOAPY_SDR_RX) return;
    _sample_rate = rate;
    sendServerCmd(0x02, (uint32_t)rate);
}

double SoapyWiFiSDR::getSampleRate(const int direction, const size_t channel) const
{
    return _sample_rate;
}

std::vector<double> SoapyWiFiSDR::listSampleRates(const int direction, const size_t channel) const
{
    std::vector<double> rates;
    rates.push_back(80000000.0);
    rates.push_back(40000000.0);
    rates.push_back(20000000.0);
    rates.push_back(10000000.0);
    rates.push_back(2500000.0);
    return rates;
}

SoapySDR::RangeList SoapyWiFiSDR::getSampleRateRange(const int direction, const size_t channel) const
{
    SoapySDR::RangeList ranges;
    ranges.push_back(SoapySDR::Range(2500000.0, 80000000.0));
    return ranges;
}

void SoapyWiFiSDR::setBandwidth(const int direction, const size_t channel, const double bw)
{
    _bandwidth = bw;
}

double SoapyWiFiSDR::getBandwidth(const int direction, const size_t channel) const
{
    return _bandwidth;
}

std::vector<double> SoapyWiFiSDR::listBandwidths(const int direction, const size_t channel) const
{
    std::vector<double> bws;
    bws.push_back(20000000.0);
    bws.push_back(40000000.0);
    bws.push_back(80000000.0);
    return bws;
}

SoapySDR::RangeList SoapyWiFiSDR::getBandwidthRange(const int direction, const size_t channel) const
{
    SoapySDR::RangeList ranges;
    ranges.push_back(SoapySDR::Range(10000000.0, 80000000.0));
    return ranges;
}

std::vector<std::string> SoapyWiFiSDR::getStreamFormats(const int direction, const size_t channel) const
{
    std::vector<std::string> formats;
    formats.push_back(SOAPY_SDR_CF32);
    formats.push_back(SOAPY_SDR_CS16);
    formats.push_back(SOAPY_SDR_CS8);
    formats.push_back(SOAPY_SDR_CU8);
    return formats;
}

std::string SoapyWiFiSDR::getNativeStreamFormat(const int direction, const size_t channel, double &fullScale) const
{
    fullScale = 512.0; // 10-bit signed full scale
    return SOAPY_SDR_CS16;
}

SoapySDR::ArgInfoList SoapyWiFiSDR::getStreamArgsInfo(const int direction, const size_t channel) const
{
    return SoapySDR::ArgInfoList();
}

SoapySDR::Stream *SoapyWiFiSDR::setupStream(const int direction, const std::string &format, const std::vector<size_t> &channels, const SoapySDR::Kwargs &args)
{
    if (direction != SOAPY_SDR_RX) {
        throw std::runtime_error("WiFiSDR only supports RX streaming");
    }
    _format = format;
    return (SoapySDR::Stream *)this;
}

void SoapyWiFiSDR::closeStream(SoapySDR::Stream *stream)
{
    disconnectServer();
}

size_t SoapyWiFiSDR::getStreamMTU(SoapySDR::Stream *stream) const
{
    return 16384; // 1 WiFiSDR frame = 16,384 samples
}

int SoapyWiFiSDR::activateStream(SoapySDR::Stream *stream, const int flags, const long long timeNs, const size_t numElems)
{
    std::lock_guard<std::mutex> lock(_mutex);
    if (!connectServer()) {
        return SOAPY_SDR_NOT_SUPPORTED;
    }
    // Set initial tuning & rate
    sendServerCmd(0x01, (uint32_t)_freq_hz);
    sendServerCmd(0x02, (uint32_t)_sample_rate);
    sendServerCmd(0x04, (uint32_t)(_gain_db * 10.0));
    return 0;
}

int SoapyWiFiSDR::deactivateStream(SoapySDR::Stream *stream, const int flags, const long long timeNs)
{
    std::lock_guard<std::mutex> lock(_mutex);
    disconnectServer();
    return 0;
}

int SoapyWiFiSDR::readStream(SoapySDR::Stream *stream, void * const *buffs, const size_t numElems, int &flags, long long &timeNs, const long timeoutUs)
{
    if (_data_sock < 0) return SOAPY_SDR_NOT_SUPPORTED;

    void *out_buf = buffs[0];
    size_t samples_read = 0;

    // Buffer management
    while (samples_read < numElems) {
        if (_rx_buffer_offset >= _rx_buffer_valid) {
            // Read next chunk from network socket
            fd_set fds;
            FD_ZERO(&fds);
            FD_SET(_data_sock, &fds);
            struct timeval tv;
            tv.tv_sec = timeoutUs / 1000000;
            tv.tv_usec = timeoutUs % 1000000;

            int sel = select(_data_sock + 1, &fds, NULL, NULL, &tv);
            if (sel <= 0) {
                if (samples_read > 0) return (int)samples_read;
                return (sel == 0) ? SOAPY_SDR_TIMEOUT : SOAPY_SDR_STREAM_ERROR;
            }

            ssize_t n = recv(_data_sock, _rx_buffer.data(), _rx_buffer.size(), 0);
            if (n <= 0) {
                if (samples_read > 0) return (int)samples_read;
                return SOAPY_SDR_STREAM_ERROR;
            }
            _rx_buffer_valid = (size_t)n;
            _rx_buffer_offset = 0;
        }

        size_t bytes_avail = _rx_buffer_valid - _rx_buffer_offset;
        // Check if data is raw 16-bit IQ (4 bytes per sample) or 8-bit IQ (2 bytes per sample)
        // Default rtl_tcp is 2 bytes per sample (uint8 I, uint8 Q).
        size_t samples_avail = bytes_avail / 2;
        size_t to_copy = std::min(numElems - samples_read, samples_avail);

        const uint8_t *in_ptr = _rx_buffer.data() + _rx_buffer_offset;

        if (_format == SOAPY_SDR_CF32) {
            std::complex<float> *cf32_out = (std::complex<float> *)out_buf + samples_read;
            for (size_t i = 0; i < to_copy; i++) {
                float real = ((float)in_ptr[2 * i] - 128.0f) / 128.0f;
                float imag = ((float)in_ptr[2 * i + 1] - 128.0f) / 128.0f;
                cf32_out[i] = std::complex<float>(real, imag);
            }
        } else if (_format == SOAPY_SDR_CS16) {
            std::complex<int16_t> *cs16_out = (std::complex<int16_t> *)out_buf + samples_read;
            for (size_t i = 0; i < to_copy; i++) {
                int16_t real = (int16_t)(((int)in_ptr[2 * i] - 128) << 8);
                int16_t imag = (int16_t)(((int)in_ptr[2 * i + 1] - 128) << 8);
                cs16_out[i] = std::complex<int16_t>(real, imag);
            }
        } else if (_format == SOAPY_SDR_CU8) {
            uint8_t *cu8_out = (uint8_t *)out_buf + (samples_read * 2);
            std::memcpy(cu8_out, in_ptr, to_copy * 2);
        } else if (_format == SOAPY_SDR_CS8) {
            int8_t *cs8_out = (int8_t *)out_buf + (samples_read * 2);
            for (size_t i = 0; i < to_copy * 2; i++) {
                cs8_out[i] = (int8_t)((int)in_ptr[i] - 128);
            }
        }

        samples_read += to_copy;
        _rx_buffer_offset += (to_copy * 2);
    }

    return (int)samples_read;
}

bool SoapyWiFiSDR::sendServerCmd(uint8_t cmd, uint32_t param)
{
    if (_data_sock < 0) return false;
    rtl_tcp_cmd_packet_t pkt;
    pkt.cmd = cmd;
    pkt.param = htonl(param);
    ssize_t w = send(_data_sock, &pkt, sizeof(pkt), MSG_NOSIGNAL);
    return (w == sizeof(pkt));
}

bool SoapyWiFiSDR::connectServer(void)
{
    if (_data_sock >= 0) return true;

    _data_sock = socket(AF_INET, SOCK_STREAM, 0);
    if (_data_sock < 0) return false;

    struct sockaddr_in serv_addr;
    std::memset(&serv_addr, 0, sizeof(serv_addr));
    serv_addr.sin_family = AF_INET;
    serv_addr.sin_port = htons(_port);

    if (inet_pton(AF_INET, _host.c_str(), &serv_addr.sin_addr) <= 0) {
        close(_data_sock);
        _data_sock = -1;
        return false;
    }

    if (connect(_data_sock, (struct sockaddr *)&serv_addr, sizeof(serv_addr)) < 0) {
        close(_data_sock);
        _data_sock = -1;
        return false;
    }

    // Read 12-byte dongle info header
    rtl_tcp_dongle_info_t dongle_info;
    ssize_t r = recv(_data_sock, &dongle_info, sizeof(dongle_info), MSG_WAITALL);
    if (r == sizeof(dongle_info)) {
        SoapySDR_logf(SOAPY_SDR_INFO, "Connected to WiFiSDR Server (magic: %.4s, tuner: %u)",
                      dongle_info.magic, ntohl(dongle_info.tuner_type));
    }

    _rx_buffer_offset = 0;
    _rx_buffer_valid = 0;
    return true;
}

void SoapyWiFiSDR::disconnectServer(void)
{
    if (_data_sock >= 0) {
        close(_data_sock);
        _data_sock = -1;
    }
}

/*******************************************************************
 * Registry Registration
 ******************************************************************/
static std::vector<SoapySDR::Kwargs> findWiFiSDR(const SoapySDR::Kwargs &args)
{
    std::vector<SoapySDR::Kwargs> results;

    const char *env_ip = getenv("WIFISDR_IP");
    std::string host = env_ip ? env_ip : "192.168.1.215";
    std::string port = "1234";
    if (args.count("host") != 0) host = args.at("host");
    if (args.count("addr") != 0) host = args.at("addr");
    if (args.count("port") != 0) port = args.at("port");

    SoapySDR::Kwargs dev;
    dev["driver"] = "wifisdr";
    dev["label"] = "WiFiSDR MicroZed (" + host + ":" + port + ")";
    dev["host"] = host;
    dev["port"] = port;
    results.push_back(dev);

    return results;
}

static SoapySDR::Device *makeWiFiSDR(const SoapySDR::Kwargs &args)
{
    return new SoapyWiFiSDR(args);
}

static SoapySDR::Registry registerWiFiSDR("wifisdr", &findWiFiSDR, &makeWiFiSDR, SOAPY_SDR_ABI_VERSION);
