#include "vlc_player_core.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <fstream>
#include <sstream>
#include <thread>
#include <utility>

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace vlc_player {
namespace {

// libVLC 3 has no call that sends the pointer to a video drawn into memory,
// opens the menu of a DVD, or sets automatic deinterlacing again. VLC's own
// interfaces do so with functions libvlccore exports. These declarations
// mirror vlc_variables.h and vlc_input.h of the pinned 3.0 sources
// (tool/vlc-sources.env); check them when that version changes.
class VlcCoreVariables {
 public:
  union Value {
    int64_t integer;
    void* address;
    struct {
      int32_t x;
      int32_t y;
    } coords;
  };

  static const VlcCoreVariables& Get() {
    static const VlcCoreVariables instance;
    return instance;
  }

  bool available() const {
    return children_ != nullptr && release_ != nullptr && type_ != nullptr &&
           set_ != nullptr && control_ != nullptr;
  }

  void SetInteger(void* object, const char* name, int64_t integer) const {
    Value value;
    value.integer = integer;
    set_(object, name, kInteger, value);
  }

  // Opens the title menu of a disc, or its root menu.
  bool OpenMenu(void* player) const {
    bool opened = false;
    // Only inputs have this variable.
    ForEachChild(player, "intf-event", kInteger, [&](void* input) {
      opened = control_(input, kInputNavMenu, nullptr) == 0 || opened;
    });
    return opened;
  }

  // Calls [use] with each video output of [player]; returns how many.
  template <typename Use>
  int ForEachVideoOutput(void* player, Use use) const {
    // Only video outputs have this variable.
    return ForEachChild(player, "mouse-moved", kCoords, use);
  }

  // Calls [use] with the children of [player] that have [variable].
  template <typename Use>
  int ForEachChild(void* player, const char* variable, int type,
                   Use use) const {
    List* list = children_(player);
    if (list == nullptr) {
      return 0;
    }
    int count = 0;
    for (int i = 0; i < list->count; ++i) {
      void* object = list->values[i].address;
      if ((type_(object, variable) & kClass) == type) {
        use(object);
        ++count;
      }
    }
    release_(list);
    return count;
  }

  void SetCoords(void* object, const char* name, int32_t x, int32_t y) const {
    Value value;
    value.coords.x = x;
    value.coords.y = y;
    set_(object, name, kCoords, value);
  }

 private:
  struct List {
    int type;
    int count;
    Value* values;
  };
  static constexpr int kInteger = 0x0030;
  static constexpr int kCoords = 0x00A0;
  static constexpr int kClass = 0x00f0;
  static constexpr int kInputNavMenu = 19;

  VlcCoreVariables() {
#ifdef _WIN32
    HMODULE core = GetModuleHandleW(L"libvlccore.dll");
    if (core == nullptr) {
      return;
    }
    const auto find = [core](const char* name) {
      return reinterpret_cast<void*>(GetProcAddress(core, name));
    };
#else
    // Already loaded as a dependency of libvlc.
    void* core = dlopen("libvlccore.so.9", RTLD_LAZY | RTLD_NOLOAD);
    if (core == nullptr) {
      return;
    }
    const auto find = [core](const char* name) { return dlsym(core, name); };
#endif
    children_ = reinterpret_cast<List* (*)(void*)>(find("vlc_list_children"));
    release_ = reinterpret_cast<void (*)(List*)>(find("vlc_list_release"));
    type_ = reinterpret_cast<int (*)(void*, const char*)>(find("var_Type"));
    set_ = reinterpret_cast<int (*)(void*, const char*, int, Value)>(
        find("var_SetChecked"));
    control_ = reinterpret_cast<int (*)(void*, int, ...)>(
        find("input_Control"));
  }

  List* (*children_)(void*) = nullptr;
  void (*release_)(List*) = nullptr;
  int (*type_)(void*, const char*) = nullptr;
  int (*set_)(void*, const char*, int, Value) = nullptr;
  int (*control_)(void*, int, ...) = nullptr;
};

int64_t NonNegative(libvlc_time_t value) {
  return std::max<int64_t>(0, value);
}

std::atomic<uint64_t> g_snapshot_counter{0};

std::string EnvironmentValue(const char* name) {
#ifdef _WIN32
  char* value = nullptr;
  size_t size = 0;
  if (_dupenv_s(&value, &size, name) != 0 || value == nullptr) {
    return "";
  }
  std::string result(value);
  std::free(value);
  return result;
#else
  const char* value = std::getenv(name);
  return value == nullptr ? "" : value;
#endif
}

std::string TemporarySnapshotPath() {
#ifdef _WIN32
  const char* env_names[] = {"TEMP", "TMP"};
  const char separator = '\\';
  std::string directory = ".";
#else
  const char* env_names[] = {"TMPDIR", "TEMP", "TMP"};
  const char separator = '/';
  std::string directory = "/tmp";
#endif
  for (const char* name : env_names) {
    const std::string value = EnvironmentValue(name);
    if (!value.empty()) {
      directory = value;
      break;
    }
  }
  if (!directory.empty() && directory.back() != '/' &&
      directory.back() != '\\') {
    directory.push_back(separator);
  }

  const auto timestamp =
      std::chrono::duration_cast<std::chrono::microseconds>(
          std::chrono::system_clock::now().time_since_epoch())
          .count();
  const uint64_t counter = g_snapshot_counter.fetch_add(1);
  std::ostringstream path;
  path << directory << "vlc_player_snapshot_" << timestamp << "_" << counter
       << ".png";
  return path.str();
}

bool ReadFileIfReady(const std::string& path, std::vector<uint8_t>* data) {
  std::ifstream file(path, std::ios::binary | std::ios::ate);
  if (!file) {
    return false;
  }
  const std::ifstream::pos_type size = file.tellg();
  if (size <= 0) {
    return false;
  }
  const auto byte_count = static_cast<std::streamsize>(size);
  data->resize(static_cast<size_t>(byte_count));
  file.seekg(0, std::ios::beg);
  file.read(reinterpret_cast<char*>(data->data()), byte_count);
  return file.good();
}

}  // namespace

VlcPlayerCore::VlcPlayerCore(std::vector<std::string> options,
                             FrameAvailableCallback on_frame_available)
    : on_frame_available_(std::move(on_frame_available)) {
  std::vector<const char*> argv;
  argv.reserve(options.size());
  for (const auto& option : options) {
    argv.push_back(option.c_str());
  }

  try {
    instance_ =
        std::make_unique<VLC::Instance>(static_cast<int>(argv.size()),
                                        argv.data());
    libvlc_log_set(instance_->get(), &VlcPlayerCore::OnLog, this);
    player_ = std::make_unique<VLC::MediaPlayer>(*instance_);
  } catch (const std::exception& error) {
    init_error_ = error.what();
    return;
  }

  player_->setVideoCallbacks(
      [this](void** planes) -> void* { return Lock(planes); },
      [this](void* picture, void* const* planes) { Unlock(picture, planes); },
      [this](void* picture) { Display(picture); });
  player_->setVideoFormatCallbacks(
      [this](char* chroma, uint32_t* width, uint32_t* height,
             uint32_t* pitches, uint32_t* lines) -> uint32_t {
        return SetupFormat(chroma, width, height, pitches, lines);
      },
      []() {});
}

// The frames handed to us are not corrected for their pixel shape: a DVD's are
// 720x480 whether the picture is 4:3 or 16:9. The track list cannot tell either,
// as it keeps the tracks of titles that were left and has no shape for a still
// menu. The size VLC would give its window is right for all of these, and it
// is logged whenever it changes.
void VlcPlayerCore::OnDisplaySize(const char* format, va_list args) {
  char buffer[128];
  if (std::vsnprintf(buffer, sizeof(buffer), format, args) < 0) {
    return;
  }
  const char* label = "'resize' ";
  const char* size = std::strstr(buffer, label);
  if (size == nullptr) {
    return;
  }
  char* end = nullptr;
  const long width = std::strtol(size + std::strlen(label), &end, 10);
  const long height = *end == 'x' ? std::strtol(end + 1, nullptr, 10) : 0;
  if (width <= 0 || height <= 0) {
    return;
  }
  std::lock_guard<std::mutex> lock(video_mutex_);
  display_width_ = static_cast<int>(width);
  display_height_ = static_cast<int>(height);
}

// VLC only reports the decoder it picked in its log. This runs on VLC's own
// threads for every message, so the format is checked before formatting.
void VlcPlayerCore::OnLog(void* data,
                          int /*level*/,
                          const libvlc_log_t* /*context*/,
                          const char* format,
                          va_list args) {
  if (data == nullptr || format == nullptr) {
    return;
  }
  if (std::strstr(format, "VoutDisplayEvent 'resize' %dx%d") != nullptr) {
    static_cast<VlcPlayerCore*>(data)->OnDisplaySize(format, args);
    return;
  }
  const bool module = std::strstr(format, "using %s module \"%s\"") != nullptr;
  if (!module &&
      std::strstr(format, "Using %s for hardware decoding") == nullptr) {
    return;
  }
  char buffer[256];
  if (std::vsnprintf(buffer, sizeof(buffer), format, args) < 0) {
    return;
  }
  const std::string message(buffer);
  const std::string start =
      module ? "using video decoder module \"" : "Using ";
  const std::string end = module ? "\"" : " for hardware decoding";
  const auto from = message.find(start);
  if (from == std::string::npos) {
    return;  // Another kind of module, such as an audio decoder.
  }
  const auto begin = from + start.size();
  const auto to = message.find(end, begin);
  if (to == std::string::npos) {
    return;
  }
  auto* self = static_cast<VlcPlayerCore*>(data);
  std::lock_guard<std::mutex> lock(self->decoder_mutex_);
  (module ? self->video_decoder_ : self->hardware_decoder_) =
      message.substr(begin, to - begin);
}

VlcPlayerCore::~VlcPlayerCore() {
  Dispose();
}

bool VlcPlayerCore::is_valid() const {
  return init_error_.empty() && player_ != nullptr;
}

const std::string& VlcPlayerCore::error() const {
  return init_error_;
}

std::string VlcPlayerCore::SetSource(const std::string& uri,
                                     const std::vector<std::string>& headers,
                                     const std::vector<std::string>&
                                         media_options,
                                     int64_t start_position,
                                     bool auto_play) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (uri.empty()) {
    return "A non-empty uri is required.";
  }

  try {
    VLC::Media media(*instance_, uri, VLC::Media::FromLocation);
    for (const auto& header : headers) {
      media.addOption(header);
    }
    for (const auto& option : media_options) {
      media.addOption(option);
    }
    if (start_position > 0) {
      std::ostringstream option;
      option << ":start-time=" << (static_cast<double>(start_position) / 1000);
      media.addOption(option.str());
    }
    {
      std::lock_guard<std::mutex> lock(decoder_mutex_);
      video_decoder_.clear();
      hardware_decoder_.clear();
    }
    player_->setMedia(media);
  } catch (const std::exception&) {
    return "Unable to create VLC media.";
  }

  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    state_override_ = "opening";
    error_code_.clear();
    error_description_.clear();
  }

  return auto_play ? Play() : "";
}

std::string VlcPlayerCore::Play() {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (!player_->play()) {
    return "VLC failed to start playback.";
  }
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    state_override_.clear();
  }
  return "";
}

std::string VlcPlayerCore::Pause() {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  player_->pause();
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    state_override_.clear();
  }
  return "";
}

std::string VlcPlayerCore::Stop() {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  player_->stop();
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    state_override_ = "stopped";
  }
  return "";
}

std::string VlcPlayerCore::SeekTo(int64_t milliseconds) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  player_->setTime(std::max<int64_t>(0, milliseconds));
  return "";
}

std::string VlcPlayerCore::SetVolume(int volume) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  const int normalized_volume = std::clamp(volume, 0, 200);
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    volume_ = normalized_volume;
  }
  player_->setVolume(normalized_volume);
  return "";
}

std::string VlcPlayerCore::SetPlaybackSpeed(double speed) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (!std::isfinite(speed) || speed <= 0) {
    return "A finite positive playback speed is required.";
  }
  player_->setRate(static_cast<float>(speed));
  return "";
}

std::string VlcPlayerCore::SetAudioDelay(int64_t microseconds) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (!player_->setAudioDelay(microseconds)) {
    return "VLC failed to set audio delay.";
  }
  return "";
}

std::string VlcPlayerCore::SetSubtitleDelay(int64_t microseconds) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (player_->setSpuDelay(microseconds) != 0) {
    return "VLC failed to set subtitle delay.";
  }
  return "";
}

std::vector<uint8_t> VlcPlayerCore::TakeSnapshot(uint32_t width,
                                                 uint32_t height,
                                                 std::string* error) {
  if (error != nullptr) {
    error->clear();
  }
  if (const auto active_error = ActiveError(); !active_error.empty()) {
    if (error != nullptr) {
      *error = active_error;
    }
    return {};
  }

  auto media = player_->media();
  if (media == nullptr) {
    if (error != nullptr) {
      *error = "No media is loaded.";
    }
    return {};
  }

  const std::string path = TemporarySnapshotPath();
  if (!player_->takeSnapshot(0, path, width, height)) {
    std::remove(path.c_str());
    if (error != nullptr) {
      *error = "VLC failed to take a snapshot.";
    }
    return {};
  }

  for (int attempt = 0; attempt < 40; ++attempt) {
    std::vector<uint8_t> data;
    if (ReadFileIfReady(path, &data)) {
      std::remove(path.c_str());
      return data;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
  }

  std::remove(path.c_str());
  if (error != nullptr) {
    *error = "VLC did not produce snapshot image data.";
  }
  return {};
}

std::vector<VlcTrackDescription> VlcPlayerCore::GetAudioTracks() {
  if (!is_valid()) {
    return {};
  }
  return TrackDescriptions(player_->audioTrackDescription());
}

std::string VlcPlayerCore::SetAudioTrack(int id) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (!player_->setAudioTrack(id)) {
    return "Audio track " + std::to_string(id) + " was not found.";
  }
  return "";
}

std::vector<VlcTrackDescription> VlcPlayerCore::GetSubtitleTracks() {
  if (!is_valid()) {
    return {};
  }
  return TrackDescriptions(player_->spuDescription());
}

std::string VlcPlayerCore::SetSubtitleTrack(int id) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (player_->setSpu(id) != 0) {
    return "Subtitle track " + std::to_string(id) + " was not found.";
  }
  return "";
}

std::string VlcPlayerCore::DisableSubtitle() {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  player_->setSpu(-1);
  return "";
}

std::string VlcPlayerCore::AddSubtitle(const std::string& uri) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (uri.empty()) {
    return "A non-empty subtitle uri is required.";
  }
  if (!player_->addSlave(VLC::MediaSlave::Type::Subtitle, uri, true)) {
    return "Failed to add subtitle: " + uri;
  }
  return "";
}

std::vector<VlcTitle> VlcPlayerCore::GetTitles() {
  if (!is_valid()) {
    return {};
  }
  libvlc_title_description_t** titles = nullptr;
  const int count = libvlc_media_player_get_full_title_descriptions(
      player_->get(), &titles);
  if (count <= 0) {
    return {};
  }
  std::vector<VlcTitle> result;
  for (int i = 0; i < count; ++i) {
    VlcTitle title;
    title.id = i;
    title.name = titles[i]->psz_name == nullptr ? "" : titles[i]->psz_name;
    title.duration = NonNegative(titles[i]->i_duration);
    title.is_menu = (titles[i]->i_flags & libvlc_title_menu) != 0;
    result.push_back(std::move(title));
  }
  libvlc_title_descriptions_release(titles, static_cast<unsigned>(count));
  return result;
}

std::vector<VlcChapter> VlcPlayerCore::GetChapters() {
  if (!is_valid()) {
    return {};
  }
  libvlc_chapter_description_t** chapters = nullptr;
  const int count = libvlc_media_player_get_full_chapter_descriptions(
      player_->get(), -1, &chapters);
  if (count <= 0) {
    return {};
  }
  std::vector<VlcChapter> result;
  for (int i = 0; i < count; ++i) {
    VlcChapter chapter;
    chapter.name = chapters[i]->psz_name == nullptr ? "" : chapters[i]->psz_name;
    chapter.start = NonNegative(chapters[i]->i_time_offset);
    result.push_back(std::move(chapter));
  }
  libvlc_chapter_descriptions_release(chapters, static_cast<unsigned>(count));
  return result;
}

int VlcPlayerCore::GetCurrentTitle() {
  return is_valid() ? player_->title() : -1;
}

std::string VlcPlayerCore::SetTitle(int id) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (id < 0 || id >= player_->titleCount()) {
    return "Title " + std::to_string(id) + " was not found.";
  }
  // Choosing a DVD's menu as a title only tries its root menu. Without one,
  // libVLC plays on but reports the menu.
  const auto& core = VlcCoreVariables::Get();
  if (id == 0 && core.available()) {
    const auto titles = GetTitles();
    if (!titles.empty() && titles.front().is_menu &&
        core.OpenMenu(player_->get())) {
      return "";
    }
  }
  player_->setTitle(id);
  return "";
}

std::string VlcPlayerCore::Navigate(unsigned action) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  player_->navigate(action);
  return "";
}

std::string VlcPlayerCore::SendMouse(double x, double y, bool click) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  const auto& core = VlcCoreVariables::Get();
  // The size of the frames on screen: the media lists the tracks of titles that
  // were left as well, and those of a disc can stay without a size.
  uint32_t width = 0;
  uint32_t height = 0;
  {
    std::lock_guard<std::mutex> lock(video_mutex_);
    width = video_width_;
    height = video_height_;
  }
  if (!core.available() || width == 0 || height == 0) {
    return "The video does not accept a pointer.";
  }
  const auto px = static_cast<int32_t>(x * width);
  const auto py = static_cast<int32_t>(y * height);
  const int outputs =
      core.ForEachVideoOutput(player_->get(), [&](void* output) {
        core.SetCoords(output, "mouse-moved", px, py);
        if (click) {
          core.SetCoords(output, "mouse-clicked", px, py);
        }
      });
  return outputs > 0 ? "" : "The video does not accept a pointer.";
}

std::string VlcPlayerCore::SetDeinterlace(int mode) {
  if (const auto error = ActiveError(); !error.empty()) {
    return error;
  }
  if (mode == 0) {
    libvlc_video_set_deinterlace(player_->get(), nullptr);
    return "";
  }
  libvlc_video_set_deinterlace(player_->get(), "yadif2x");
  if (mode < 0) {
    const auto& core = VlcCoreVariables::Get();
    if (!core.available()) {
      return "Automatic deinterlacing is not available.";
    }
    core.SetInteger(player_->get(), "deinterlace", -1);
    core.ForEachVideoOutput(player_->get(), [&](void* output) {
      core.SetInteger(output, "deinterlace", -1);
    });
  }
  return "";
}

VlcMediaInfo VlcPlayerCore::GetMediaInfo() {
  VlcMediaInfo info;
  if (!is_valid()) {
    return info;
  }

  info.duration = NonNegative(player_->length());
  auto media = player_->media();
  if (media == nullptr) {
    return info;
  }

  info.title = media->meta(libvlc_meta_Title);
  info.artist = media->meta(libvlc_meta_Artist);
  info.album = media->meta(libvlc_meta_Album);

  for (const auto& track : media->tracks()) {
    auto track_info = MediaTrackInfo(track);
    switch (track.type()) {
      case VLC::MediaTrack::Type::Audio:
        info.audio_tracks.push_back(std::move(track_info));
        break;
      case VLC::MediaTrack::Type::Video:
        info.video_tracks.push_back(std::move(track_info));
        break;
      case VLC::MediaTrack::Type::Subtitle:
        info.subtitle_tracks.push_back(std::move(track_info));
        break;
      default:
        break;
    }
  }
  return info;
}

VlcMediaStats VlcPlayerCore::GetMediaStats() {
  VlcMediaStats result;
  if (!is_valid()) {
    return result;
  }

  auto media = player_->media();
  if (media == nullptr) {
    return result;
  }

  libvlc_media_stats_t stats{};
  if (!media->stats(&stats)) {
    return result;
  }

  result.available = true;
  {
    std::lock_guard<std::mutex> lock(decoder_mutex_);
    result.video_decoder = video_decoder_;
    result.hardware_decoder = hardware_decoder_;
  }
  result.read_bytes = stats.i_read_bytes;
  result.input_bitrate = stats.f_input_bitrate;
  result.demux_read_bytes = stats.i_demux_read_bytes;
  result.demux_bitrate = stats.f_demux_bitrate;
  result.demux_corrupted = stats.i_demux_corrupted;
  result.demux_discontinuity = stats.i_demux_discontinuity;
  result.decoded_video = stats.i_decoded_video;
  result.decoded_audio = stats.i_decoded_audio;
  result.displayed_pictures = stats.i_displayed_pictures;
  result.lost_pictures = stats.i_lost_pictures;
  result.played_audio_buffers = stats.i_played_abuffers;
  result.lost_audio_buffers = stats.i_lost_abuffers;
  result.sent_packets = stats.i_sent_packets;
  result.sent_bytes = stats.i_sent_bytes;
  result.send_bitrate = stats.f_send_bitrate;
  return result;
}

VlcSnapshot VlcPlayerCore::Snapshot() {
  VlcSnapshot snapshot;
  if (!is_valid()) {
    std::lock_guard<std::mutex> lock(state_mutex_);
    snapshot.volume = volume_;
    if (!error_description_.empty()) {
      snapshot.error_code =
          error_code_.empty() ? "create_failed" : error_code_;
    }
    snapshot.error_description = error_description_;
    return snapshot;
  }

  auto media = player_->media();
  if (media == nullptr) {
    std::lock_guard<std::mutex> lock(state_mutex_);
    snapshot.state = state_override_.empty() ? "idle" : state_override_;
    snapshot.volume = volume_;
    snapshot.error_code = error_code_;
    snapshot.error_description = error_description_;
    return snapshot;
  }

  const libvlc_state_t state = player_->state();
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (state == libvlc_Error) {
      error_code_ = "playback_error";
      error_description_ = "VLC encountered an error while playing the media.";
    }
    if (!state_override_.empty()) {
      snapshot.state = state_override_;
    } else if (state == libvlc_NothingSpecial) {
      // libVLC has the media but its input has not begun yet. "idle" after
      // "opening" would read as if it had given up.
      snapshot.state = "opening";
    } else {
      snapshot.state = StateName(state);
    }
    snapshot.volume = volume_;
    snapshot.error_code = error_code_;
    snapshot.error_description = error_description_;
  }
  snapshot.position = NonNegative(player_->time());
  snapshot.duration = NonNegative(player_->length());
  snapshot.playback_speed = static_cast<double>(player_->rate());
  snapshot.audio_delay = player_->audioDelay();
  snapshot.subtitle_delay = player_->spuDelay();
  snapshot.is_ready = IsReadyState(snapshot.state);
  snapshot.is_seekable = player_->isSeekable();
  snapshot.is_live = IsLiveState(snapshot.state) && snapshot.duration == 0 &&
                     !snapshot.is_seekable;
  {
    std::lock_guard<std::mutex> lock(video_mutex_);
    snapshot.video_width = video_width_;
    snapshot.video_height = video_height_;
    if (video_width_ > 0 && video_height_ > 0 && display_height_ > 0) {
      // Only the ratio counts, as VLC may keep an earlier height. VLC rounds
      // down, so less than one of its pixels is no other shape. Like VLC and
      // mpv, enlarge one side rather than shrink the other.
      const int64_t wide = int64_t{display_width_} * video_height_;
      const int64_t tall = int64_t{display_height_} * video_width_;
      const int64_t pixel = (std::max)(video_width_, video_height_);
      if (wide > tall + pixel) {
        snapshot.video_width = std::llround(
            static_cast<double>(wide) / display_height_);
      } else if (tall > wide + pixel) {
        snapshot.video_height = std::llround(
            static_cast<double>(tall) / display_width_);
      }
    }
  }
  return snapshot;
}

bool VlcPlayerCore::CopyPixels(const uint8_t** out_buffer,
                               uint32_t* width,
                               uint32_t* height) {
  std::lock_guard<std::mutex> lock(video_mutex_);
  if (render_buffer_.empty()) {
    return false;
  }
  if (texture_generation_ != render_generation_) {
    texture_buffer_ = render_buffer_;
    texture_generation_ = render_generation_;
  }
  *out_buffer = texture_buffer_.data();
  *width = video_width_;
  *height = video_height_;
  return true;
}

void VlcPlayerCore::Dispose() {
  if (disposed_.exchange(true)) {
    return;
  }
  if (player_ != nullptr) {
    libvlc_video_set_callbacks(player_->get(), nullptr, nullptr, nullptr,
                               nullptr);
    libvlc_video_set_format_callbacks(player_->get(), nullptr, nullptr);
    player_->stop();
    player_.reset();
  }
  on_frame_available_ = nullptr;
  if (instance_ != nullptr) {
    // Waits for running callbacks, which use this object.
    libvlc_log_unset(instance_->get());
  }
  instance_.reset();
}

uint32_t VlcPlayerCore::SetupFormat(char* chroma,
                                    uint32_t* width,
                                    uint32_t* height,
                                    uint32_t* pitches,
                                    uint32_t* lines) {
  // Our vmem output negotiates visible, rotated dimensions. Media tracks may
  // still be unparsed here, and their unrotated sizes must not override them.
  std::memcpy(chroma, "RGBA", 4);
  pitches[0] = *width * 4;
  lines[0] = *height;
  ResizeVideoBuffer(*width, *height, pitches[0]);
  return 1;
}

void* VlcPlayerCore::Lock(void** planes) {
  video_mutex_.lock();
  if (frame_buffer_.empty()) {
    video_mutex_.unlock();
    planes[0] = nullptr;
    return nullptr;
  }
  planes[0] = frame_buffer_.data();
  return this;
}

void VlcPlayerCore::Unlock(void* picture, void* const* planes) {
  if (picture == nullptr) {
    return;
  }
  std::swap(frame_buffer_, render_buffer_);
  ++render_generation_;
  video_mutex_.unlock();
}

void VlcPlayerCore::Display(void* picture) {
  if (!disposed_.load() && on_frame_available_) {
    on_frame_available_();
  }
}

void VlcPlayerCore::ResizeVideoBuffer(uint32_t width,
                                      uint32_t height,
                                      uint32_t pitch) {
  std::lock_guard<std::mutex> lock(video_mutex_);
  const auto buffer_size = static_cast<size_t>(pitch) * height;
  if (video_width_ == width && video_height_ == height &&
      video_pitch_ == pitch && frame_buffer_.size() == buffer_size) {
    return;
  }
  video_width_ = width;
  video_height_ = height;
  video_pitch_ = pitch;
  frame_buffer_.assign(buffer_size, 0);
  render_buffer_.assign(buffer_size, 0);
  texture_buffer_.assign(buffer_size, 0);
  render_generation_ = 0;
  texture_generation_ = 0;
}

#ifdef VLC_PLAYER_TESTING
void VlcPlayerCore::ResizeVideoBufferForTesting(uint32_t width,
                                                uint32_t height,
                                                uint32_t pitch) {
  ResizeVideoBuffer(width, height, pitch);
}

void VlcPlayerCore::SimulateFrameForTesting(uint8_t value) {
  std::lock_guard<std::mutex> lock(video_mutex_);
  if (frame_buffer_.empty()) {
    return;
  }
  std::fill(frame_buffer_.begin(), frame_buffer_.end(), value);
  std::swap(frame_buffer_, render_buffer_);
  ++render_generation_;
}

const uint8_t* VlcPlayerCore::FrameBufferDataForTesting() const {
  std::lock_guard<std::mutex> lock(video_mutex_);
  return frame_buffer_.data();
}

size_t VlcPlayerCore::FrameBufferSizeForTesting() const {
  std::lock_guard<std::mutex> lock(video_mutex_);
  return frame_buffer_.size();
}

uint64_t VlcPlayerCore::RenderGenerationForTesting() const {
  std::lock_guard<std::mutex> lock(video_mutex_);
  return render_generation_;
}

uint64_t VlcPlayerCore::TextureGenerationForTesting() const {
  std::lock_guard<std::mutex> lock(video_mutex_);
  return texture_generation_;
}
#endif  // VLC_PLAYER_TESTING

std::string VlcPlayerCore::ActiveError() const {
  if (disposed_.load()) {
    return "The vlc_player has been disposed.";
  }
  if (!init_error_.empty()) {
    return init_error_;
  }
  if (player_ == nullptr) {
    return "The VLC media player is not available.";
  }
  return "";
}

std::string VlcPlayerCore::StateName(libvlc_state_t state) {
  switch (state) {
    case libvlc_Opening:
      return "opening";
    case libvlc_Buffering:
      return "buffering";
    case libvlc_Playing:
      return "playing";
    case libvlc_Paused:
      return "paused";
    case libvlc_Stopped:
      return "stopped";
    case libvlc_Ended:
      return "ended";
    case libvlc_Error:
      return "error";
    default:
      return "idle";
  }
}

bool VlcPlayerCore::IsReadyState(const std::string& state) {
  return state == "playing" || state == "paused" || state == "stopped" ||
         state == "ended";
}

bool VlcPlayerCore::IsLiveState(const std::string& state) {
  return state == "buffering" || state == "playing" || state == "paused";
}

std::string VlcPlayerCore::FourCCString(uint32_t value) {
  char codec[5] = {
      static_cast<char>(value & 0xff),
      static_cast<char>((value >> 8) & 0xff),
      static_cast<char>((value >> 16) & 0xff),
      static_cast<char>((value >> 24) & 0xff),
      '\0',
  };
  for (int i = 0; i < 4; ++i) {
    if (codec[i] < 32 || codec[i] > 126) {
      return "";
    }
  }
  return codec;
}

std::string VlcPlayerCore::TrackTypeName(VLC::MediaTrack::Type type) {
  switch (type) {
    case VLC::MediaTrack::Type::Audio:
      return "audio";
    case VLC::MediaTrack::Type::Video:
      return "video";
    case VLC::MediaTrack::Type::Subtitle:
      return "subtitle";
    default:
      return "unknown";
  }
}

VlcMediaTrackInfo VlcPlayerCore::MediaTrackInfo(const VLC::MediaTrack& track) {
  VlcMediaTrackInfo info;
  info.type = TrackTypeName(track.type());
  info.codec = FourCCString(track.codec());
  info.language = track.language();
  info.bitrate = track.bitrate();
  if (track.type() == VLC::MediaTrack::Type::Video) {
    info.width = track.width();
    info.height = track.height();
  }
  if (track.type() == VLC::MediaTrack::Type::Audio) {
    info.channels = track.channels();
    info.sample_rate = track.rate();
  }
  return info;
}

std::vector<VlcTrackDescription> VlcPlayerCore::TrackDescriptions(
    const std::vector<VLC::TrackDescription>& tracks) {
  std::vector<VlcTrackDescription> result;
  result.reserve(tracks.size());
  for (const auto& track : tracks) {
    result.push_back(VlcTrackDescription{
        track.id(),
        track.name(),
        "",
    });
  }
  return result;
}

}  // namespace vlc_player
