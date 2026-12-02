#import "engine_core/ec_web_contents_private.h"

#include <algorithm>
#include <memory>
#include <optional>
#include <variant>
#include <vector>

#include "base/apple/foundation_util.h"
#include "base/functional/bind.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/pickle.h"
#include "base/strings/sys_string_conversions.h"
#include "base/supports_user_data.h"
#include "base/task/bind_post_task.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/i18n/rtl.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/chrome_content_browser_client_navigation_throttles.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/devtools/devtools_toggle_action.h"
#include "chrome/browser/devtools/devtools_window.h"
#include "chrome/browser/external_protocol/external_protocol_handler.h"
#include "chrome/browser/picture_in_picture/picture_in_picture_window_manager.h"
#include "chrome/browser/printing/print_view_manager_common.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/resource_coordinator/tab_lifecycle_unit_external.h"
#include "chrome/browser/ssl/chrome_security_state_util.h"
#include "chrome/browser/translate/chrome_translate_client.h"
#include "chrome/browser/ui/autofill/payments/chrome_payments_autofill_client.h"
#include "chrome/browser/ui/login/login_handler.h"
#include "chrome/browser/ui/tabs/public/tab_features.h"
#include "chrome/browser/ui/views/overlay/video_overlay_window_views.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "components/autofill/content/browser/content_autofill_client.h"
#include "components/autofill/core/browser/data_model/payments/credit_card.h"
#include "components/autofill/core/browser/payments/payments_autofill_client.h"
#include "components/content_settings/core/browser/content_settings_registry.h"
#include "components/content_settings/core/common/content_settings_pattern.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/download/public/common/download_url_parameters.h"
#include "components/favicon/content/content_favicon_driver.h"
#include "components/favicon/core/favicon_driver_observer.h"
#include "components/find_in_page/find_result_observer.h"
#include "components/find_in_page/find_tab_helper.h"
#include "components/find_in_page/find_types.h"
#include "components/input/native_web_keyboard_event.h"
#include "components/javascript_dialogs/app_modal_dialog_controller.h"
#include "components/javascript_dialogs/app_modal_dialog_manager.h"
#include "components/javascript_dialogs/app_modal_dialog_view.h"
#include "components/javascript_dialogs/tab_modal_dialog_manager_delegate.h"
#include "components/javascript_dialogs/tab_modal_dialog_view.h"
#include "components/js_injection/browser/js_communication_host.h"
#include "components/js_injection/browser/web_message.h"
#include "components/js_injection/browser/web_message_host.h"
#include "components/js_injection/browser/web_message_host_factory.h"
#include "components/js_injection/common/enum.mojom.h"
#include "components/permissions/permission_prompt.h"
#include "components/permissions/permission_request.h"
#include "components/permissions/permission_request_manager.h"
#include "components/permissions/permission_uma_constants.h"
#include "components/permissions/permission_util.h"
#include "components/permissions/request_type.h"
#include "components/security_state/core/security_state.h"
#include "components/sessions/content/content_serialized_navigation_builder.h"
#include "components/sessions/core/serialized_navigation_entry.h"
#include "components/tabs/public/tab_interface.h"
#include "components/shared_highlighting/core/common/fragment_directives_utils.h"
#include "components/shared_highlighting/core/common/shared_highlighting_metrics.h"
#include "components/translate/core/browser/translate_manager.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "components/zoom/page_zoom.h"
#include "components/zoom/zoom_controller.h"
#include "components/zoom/zoom_observer.h"
#include "content/browser/media/media_web_contents_observer.h"
#include "content/browser/web_contents/web_contents_impl.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/host_zoom_map.h"
#include "content/public/browser/context_menu_params.h"
#include "content/public/browser/download_manager.h"
#include "content/public/browser/javascript_dialog_manager.h"
#include "content/public/browser/keyboard_event_processing_result.h"
#include "content/public/browser/media_session.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/navigation_details.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/navigation_throttle.h"
#include "content/public/browser/navigation_throttle_registry.h"
#include "content/public/browser/page_navigator.h"
#include "content/public/browser/reload_type.h"
#include "content/public/browser/picture_in_picture_window_controller.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/render_widget_host_view.h"
#include "content/public/browser/restore_type.h"
#include "content/public/browser/weak_document_ptr.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/common/isolated_world_ids.h"
#import "engine_core/ec_browser_context_private.h"
#import "engine_core/ec_browser_window.h"
#include "media/mojo/mojom/media_player.mojom.h"
#include "mojo/public/cpp/bindings/remote.h"
#include "net/base/apple/url_conversions.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"
#include "net/http/http_request_headers.h"
#include "net/traffic_annotation/network_traffic_annotation.h"
#include "services/network/public/cpp/data_element.h"
#include "services/network/public/cpp/resource_request_body.h"
#include "services/service_manager/public/cpp/interface_provider.h"
#include "skia/ext/skia_utils_mac.h"
#include "third_party/blink/public/common/context_menu_data/context_menu_data.h"
#include "third_party/blink/public/common/input/web_input_event.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "third_party/blink/public/mojom/context_menu/context_menu.mojom-shared.h"
#include "third_party/blink/public/mojom/link_to_text/link_to_text.mojom.h"
#include "third_party/blink/public/mojom/loader/referrer.mojom.h"
#include "ui/base/l10n/l10n_util.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "url/origin.h"
#include "url/url_constants.h"

@interface ECCardOffer ()
- (instancetype)initWithCard:(const autofill::CreditCard&)card
            securityCodeOnly:(BOOL)securityCodeOnly;
@end

@interface ECContextMenu ()
- (instancetype)initWithFrame:(content::RenderFrameHost&)frame
                       params:(const content::ContextMenuParams&)params;
@end

@interface ECWebContents ()
// Asks the delegate for a new window, with the modifier keys of the click or
// key press behind the request when it came from one.
- (void)requestNewWindowWithURL:(const GURL&)url
                    disposition:(WindowOpenDisposition)disposition
                    userGesture:(BOOL)userGesture;
@end

namespace {

// The sessionState format, and how much of an entry is kept (Chrome's
// session commands keep less; page state past it is cut).
constexpr int kSessionStateVersion = 1;
constexpr int kSessionEntryMaxSize = 1 << 20;

// The content settings of permissions the user set for the URL's site.
NSDictionary<NSString*, NSNumber*>* SitePermissions(Profile* profile,
                                                     const GURL& url) {
  NSMutableDictionary<NSString*, NSNumber*>* permissions =
      [NSMutableDictionary dictionary];
  HostContentSettingsMap* map =
      HostContentSettingsMapFactory::GetForProfile(profile);
  for (const content_settings::ContentSettingsInfo* info :
       *content_settings::ContentSettingsRegistry::GetInstance()) {
    ContentSettingsType type = info->website_settings_info()->type();
    std::optional<permissions::RequestType> request =
        permissions::ContentSettingsTypeToRequestTypeIfExists(type);
    if (!request || !permissions::PermissionUtil::IsPermission(type)) {
      continue;
    }
    content_settings::SettingInfo setting_info;
    ContentSetting setting =
        map->GetContentSetting(url, url, type, &setting_info);
    bool decided =
        setting == CONTENT_SETTING_ALLOW || setting == CONTENT_SETTING_BLOCK;
    if (setting_info.source != content_settings::SettingSource::kUser ||
        setting_info.primary_pattern == ContentSettingsPattern::Wildcard() ||
        !decided) {
      continue;
    }
    permissions[@(permissions::PermissionKeyForRequestType(*request))] =
        @(setting == CONTENT_SETTING_ALLOW);
  }
  return permissions;
}

void SetSitePermission(Profile* profile,
                       const GURL& url,
                       NSString* permission,
                       BOOL allowed) {
  for (const content_settings::ContentSettingsInfo* info :
       *content_settings::ContentSettingsRegistry::GetInstance()) {
    ContentSettingsType type = info->website_settings_info()->type();
    std::optional<permissions::RequestType> request =
        permissions::ContentSettingsTypeToRequestTypeIfExists(type);
    if (request &&
        std::string_view(permission.UTF8String) ==
            permissions::PermissionKeyForRequestType(*request)) {
      HostContentSettingsMapFactory::GetForProfile(profile)
          ->SetContentSettingDefaultScope(
              url, url, type,
              allowed ? CONTENT_SETTING_ALLOW : CONTENT_SETTING_BLOCK);
      return;
    }
  }
}

// Asks the shell instead of showing Chrome's permission bubble.
class PermissionPromptBridge : public permissions::PermissionPrompt {
 public:
  PermissionPromptBridge(ECWebContents* owner, Delegate* delegate)
      : delegate_(delegate) {
    NSMutableArray<NSString*>* permissions = [NSMutableArray array];
    for (const auto& request : delegate->Requests()) {
      [permissions addObject:@(permissions::PermissionKeyForRequestType(
                                 request->request_type()))];
    }
    base::WeakPtr<PermissionPromptBridge> weak = weak_factory_.GetWeakPtr();
    [owner.delegate webContents:owner
            requestsPermissions:permissions
                      forOrigin:net::NSURLWithGURL(
                                    delegate->GetRequestingOrigin())
              completionHandler:^(BOOL allow) {
                // Deciding destroys the prompt, which may not be shown yet.
                base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
                    FROM_HERE, base::BindOnce(&PermissionPromptBridge::Decide,
                                              weak, allow));
              }];
  }

  bool UpdateAnchor() override { return true; }
  TabSwitchingBehavior GetTabSwitchingBehavior() override {
    return kKeepPromptAlive;
  }
  permissions::PermissionPromptDisposition GetPromptDisposition()
      const override {
    return permissions::PermissionPromptDisposition::CUSTOM_MODAL_DIALOG;
  }
  bool IsAskPrompt() const override { return true; }
  std::optional<gfx::Rect> GetViewBoundsInScreen() const override {
    return std::nullopt;
  }
  std::vector<permissions::ElementAnchoredBubbleVariant> GetPromptVariants()
      const override {
    return {};
  }
  std::optional<permissions::feature_params::PermissionElementPromptPosition>
  GetPromptPosition() const override {
    return std::nullopt;
  }

 private:
  void Decide(bool allow) {
    allow ? delegate_->Accept(std::monostate())
          : delegate_->Deny(std::monostate());
  }

  raw_ptr<Delegate> delegate_;
  base::WeakPtrFactory<PermissionPromptBridge> weak_factory_{this};
};

// What the bridge learns of a web contents for its delegate: Chrome's
// BrowserWebContentsDelegate is the tab's WebContentsDelegate, so page state
// comes from observing the web contents and its helpers.
class WebContentsDelegateBridge : public content::WebContentsObserver,
                                  public zoom::ZoomObserver,
                                  public find_in_page::FindResultObserver,
                                  public favicon::FaviconDriverObserver {
 public:
  explicit WebContentsDelegateBridge(ECWebContents* owner) : owner_(owner) {}

  using content::WebContentsObserver::Observe;

  // A page Chrome made that is destroyed before it became a tab (its opener
  // closed, or no browser took it) was never the shell's.
  void WebContentsDestroyed() override { [owner_ contentsWillBeDestroyed]; }

  void OnZoomChanged(
      const zoom::ZoomController::ZoomChangedEventData& data) override {
    if ([owner_.delegate
            respondsToSelector:@selector(webContentsDidChangeZoom:)]) {
      [owner_.delegate webContentsDidChangeZoom:owner_];
    }
  }

  void OnZoomControllerDestroyed(zoom::ZoomController* controller) override {
    controller->RemoveObserver(this);
  }

  void OnTextSelectionChanged(content::RenderFrameHost* render_frame_host,
                              std::u16string_view selected_text) override {
    if ([owner_.delegate respondsToSelector:@selector
                         (webContents:didChangeSelection:)]) {
      [owner_.delegate webContents:owner_
                didChangeSelection:base::SysUTF16ToNSString(selected_text)];
    }
  }

  std::unique_ptr<permissions::PermissionPrompt> CreatePermissionPrompt(
      content::WebContents* contents,
      permissions::PermissionPrompt::Delegate* delegate) {
    if (![owner_.delegate
            respondsToSelector:@selector
            (webContents:requestsPermissions:forOrigin:completionHandler:)]) {
      return nullptr;
    }
    return std::make_unique<PermissionPromptBridge>(owner_, delegate);
  }

  // The page's title, URL, loading state, history, sound, security state,
  // favicon or renderer may have changed.
  void ReportUpdate() { [owner_.delegate webContentsDidUpdate:owner_]; }

  void DidStartLoading() override { ReportUpdate(); }
  void DidStopLoading() override { ReportUpdate(); }
  void DidStartNavigation(content::NavigationHandle* handle) override {
    ReportUpdate();
  }
  void TitleWasSet(content::NavigationEntry* entry) override { ReportUpdate(); }
  void NavigationEntryChanged(
      const content::EntryChangedDetails& change_details) override {
    ReportUpdate();
  }
  void NavigationEntriesDeleted() override { ReportUpdate(); }
  void NavigationListPruned(
      const content::PrunedDetails& pruned_details) override {
    ReportUpdate();
  }
  void OnAudioStateChanged(bool audible) override { ReportUpdate(); }
  void DidUpdateAudioMutingState(bool muted) override { ReportUpdate(); }
  void DidChangeVisibleSecurityState() override { ReportUpdate(); }
  void PrimaryMainFrameRenderProcessGone(
      base::TerminationStatus status) override {
    ReportUpdate();
  }

  // The favicon image arrives after its URL.
  void OnFaviconUpdated(favicon::FaviconDriver* favicon_driver,
                        NotificationIconType notification_icon_type,
                        const GURL& icon_url,
                        bool icon_url_changed,
                        const gfx::Image& image) override {
    ReportUpdate();
  }

  void MediaStartedPlaying(const MediaPlayerInfo& video_type,
                           const content::MediaPlayerId& id) override {
    player_ = id;
    player_has_video_ = video_type.has_video;
    player_playing_ = true;
    ReportMediaChange();
  }

  void MediaStoppedPlaying(const MediaPlayerInfo& video_type,
                           const content::MediaPlayerId& id,
                           MediaStoppedReason reason) override {
    if (player_ == id) {
      player_playing_ = false;
    }
    ReportMediaChange();
  }

  void MediaDestroyed(const content::MediaPlayerId& id) override {
    if (player_ == id) {
      player_.reset();
    }
    ReportMediaChange();
  }

  // The player that last started playing, whether it has video and whether it
  // plays. The media session leaves out a player that never played sound and
  // one in a muted tab, so the page's media is this player while the session
  // has none.
  std::optional<content::MediaPlayerId> player_;
  bool player_has_video_ = false;
  bool player_playing_ = false;

  void MediaPictureInPictureChanged(bool is_picture_in_picture) override {
    ReportMediaChange();
  }

  // Reported once the call returns, as the media session updates after
  // these.
  void ReportMediaChange() {
    __weak ECWebContents* owner = owner_;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(^{
          if (owner.contents) {
            [owner.delegate webContentsDidUpdate:owner];
          }
        }));
  }

  void LoadProgressChanged(double progress) override {
    if ([owner_.delegate respondsToSelector:@selector
                         (webContents:didChangeLoadProgress:)]) {
      [owner_.delegate webContents:owner_ didChangeLoadProgress:progress];
    }
  }

  void DidFinishNavigation(content::NavigationHandle* handle) override {
    ReportUpdate();
    if (handle->HasCommitted() && handle->IsInPrimaryMainFrame() &&
        !handle->IsSameDocument() &&
        [owner_.delegate respondsToSelector:@selector
                         (webContents:didCommitNavigationIsHistory:)]) {
      [owner_.delegate webContents:owner_
          didCommitNavigationIsHistory:handle->IsHistory()];
    }
  }

  // Blink reports the first frame with content of the primary page from the
  // frame's presentation feedback.
  void DidFirstVisuallyNonEmptyPaint() override { ReportFirstFrame(owner_); }

  // Shown again after its document drew, the view embeds a new surface of the
  // page in a new compositor. A copy of one pixel of that surface asks the
  // display to draw it and completes once it has.
  void OnVisibilityChanged(content::Visibility visibility) override {
    content::RenderWidgetHostView* view =
        web_contents()->GetRenderWidgetHostView();
    if (visibility != content::Visibility::VISIBLE || !view ||
        !web_contents()->CompletedFirstVisuallyNonEmptyPaint() ||
        ![owner_.delegate
            respondsToSelector:@selector(webContentsDidPresentFirstFrame:)]) {
      return;
    }
    view->CopyFromSurface(
        gfx::Rect(1, 1), gfx::Size(1, 1), base::TimeDelta(),
        base::BindPostTaskToCurrentDefault(base::BindOnce(
            &WebContentsDelegateBridge::DidCopyPixel,
            weak_factory_.GetWeakPtr())));
  }

  void DidCopyPixel(const content::CopyFromSurfaceResult& result) {
    ReportFirstFrame(owner_);
  }

  static void ReportFirstFrame(ECWebContents* owner) {
    if ([owner.delegate
            respondsToSelector:@selector(webContentsDidPresentFirstFrame:)]) {
      [owner.delegate webContentsDidPresentFirstFrame:owner];
    }
  }

  // The modifier keys held at the last click or key press in the page, which
  // a link it opens follows (kRawKeyDown is the key press; kKeyDown is not
  // reported here).
  void DidGetUserInteraction(const blink::WebInputEvent& event) override {
    using Type = blink::WebInputEvent::Type;
    Type type = event.GetType();
    if (type != Type::kMouseDown && type != Type::kRawKeyDown) {
      return;
    }
    int modifiers = event.GetModifiers();
    last_interaction_ = base::TimeTicks::Now();
    last_modifier_flags_ = 0;
    if (modifiers & blink::WebInputEvent::kShiftKey) {
      last_modifier_flags_ |= NSEventModifierFlagShift;
    }
    if (modifiers & blink::WebInputEvent::kControlKey) {
      last_modifier_flags_ |= NSEventModifierFlagControl;
    }
    if (modifiers & blink::WebInputEvent::kAltKey) {
      last_modifier_flags_ |= NSEventModifierFlagOption;
    }
    if (modifiers & blink::WebInputEvent::kMetaKey) {
      last_modifier_flags_ |= NSEventModifierFlagCommand;
    }
  }

  // The flags of the last click or key press if it was within the last
  // second, so a request long after it (a script's window.open() during the
  // activation window) reports none.
  NSEventModifierFlags recent_modifier_flags() const {
    return base::TimeTicks::Now() - last_interaction_ <= base::Seconds(1)
               ? last_modifier_flags_
               : 0;
  }

  // find_in_page::FindResultObserver:
  void OnFindResultAvailable(content::WebContents* web_contents) override {
    if ([owner_.delegate respondsToSelector:@selector
                         (webContents:didFindMatches:activeMatch:)]) {
      const find_in_page::FindNotificationDetails& result =
          find_in_page::FindTabHelper::FromWebContents(web_contents)
              ->find_result();
      [owner_.delegate webContents:owner_
                    didFindMatches:result.number_of_matches()
                       activeMatch:std::max(0, result.active_match_ordinal())];
    }
  }

 private:
  NSEventModifierFlags last_modifier_flags_ = 0;
  base::TimeTicks last_interaction_;
  __weak ECWebContents* owner_;
  base::WeakPtrFactory<WebContentsDelegateBridge> weak_factory_{this};
};

// A tab's alert, confirm, prompt or leave-page question, asked of the web
// contents' delegate in place of Chrome's Views dialog. It deletes itself
// once answered or withdrawn, or as its page goes, as Chrome's dialog closes
// with its tab before the manager expects no dialog. The answer is posted,
// because the manager takes one only after this dialog is returned to it.
class TabModalDialog : public javascript_dialogs::TabModalDialogView,
                       public content::WebContentsObserver {
 public:
  static base::WeakPtr<TabModalDialogView> Run(
      content::WebContents* contents,
      ECJavaScriptDialogType type,
      const std::u16string& message,
      const std::u16string& default_text,
      content::JavaScriptDialogManager::DialogClosedCallback callback) {
    auto* dialog = new TabModalDialog(contents, std::move(callback));
    ECWebContents* owner = dialog->owner_;
    base::WeakPtr<TabModalDialogView> weak = dialog->weak_factory_.GetWeakPtr();
    base::WeakPtr<TabModalDialog> weak_dialog =
        dialog->weak_factory_.GetWeakPtr();
    // Without the method, alerts and leave-page questions go ahead, and
    // confirms and prompts are declined.
    if (![owner.delegate
            respondsToSelector:@selector
            (webContents:runJavaScriptDialog:message:defaultText:
                completionHandler:)]) {
      PostAnswer(weak_dialog,
                 type == ECJavaScriptDialogTypeAlert ||
                     type == ECJavaScriptDialogTypeBeforeUnload,
                 std::u16string());
      return weak;
    }
    [owner.delegate webContents:owner
            runJavaScriptDialog:type
                        message:base::SysUTF16ToNSString(message)
                    defaultText:base::SysUTF16ToNSString(default_text)
              completionHandler:^(BOOL accepted, NSString* text) {
                PostAnswer(weak_dialog, accepted,
                           base::SysNSStringToUTF16(text));
              }];
    return weak;
  }

  void CloseDialogWithoutCallback() override {
    if ([owner_.delegate respondsToSelector:@selector
                         (webContentsDidDismissJavaScriptDialog:)]) {
      [owner_.delegate webContentsDidDismissJavaScriptDialog:owner_];
    }
    delete this;
  }

  std::u16string GetUserInput() override { return input_; }

  void WebContentsDestroyed() override { CloseDialogWithoutCallback(); }

 private:
  TabModalDialog(
      content::WebContents* contents,
      content::JavaScriptDialogManager::DialogClosedCallback callback)
      : content::WebContentsObserver(contents),
        owner_([ECWebContents fromContents:contents]),
        callback_(std::move(callback)) {}
  ~TabModalDialog() override = default;

  static void PostAnswer(base::WeakPtr<TabModalDialog> dialog,
                         bool accepted,
                         const std::u16string& text) {
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE,
        base::BindOnce(&TabModalDialog::Answer, dialog, accepted, text));
  }

  // The callback is the manager's: it answers the page only while its weak
  // pointer to this dialog is live, and deletes nothing.
  void Answer(bool accepted, const std::u16string& text) {
    input_ = text;
    std::move(callback_).Run(accepted, text);
    delete this;
  }

  __weak ECWebContents* owner_;
  content::JavaScriptDialogManager::DialogClosedCallback callback_;
  std::u16string input_;
  base::WeakPtrFactory<TabModalDialog> weak_factory_{this};
};

// TabModalDialogManager's delegate for EngineCore's tabs (patches/0026).
// Every dialog goes to the shell, as before the tabs were in browsers: a
// background tab's dialog is not held back, a hidden tab's dialog stays until
// the user answers it, and each tab asks its own leave-page questions, since
// the shell decides what to show.
class JavaScriptDialogDelegate
    : public javascript_dialogs::TabModalDialogManagerDelegate {
 public:
  explicit JavaScriptDialogDelegate(content::WebContents* contents)
      : contents_(contents) {}

  base::WeakPtr<javascript_dialogs::TabModalDialogView> CreateNewDialog(
      content::WebContents* alerting_web_contents,
      const std::u16string& title,
      content::JavaScriptDialogType dialog_type,
      const std::u16string& message_text,
      const std::u16string& default_prompt_text,
      content::JavaScriptDialogManager::DialogClosedCallback dialog_callback,
      base::OnceClosure dialog_closed_callback) override {
    // ECJavaScriptDialogType matches content::JavaScriptDialogType.
    return TabModalDialog::Run(contents_,
                               static_cast<ECJavaScriptDialogType>(dialog_type),
                               message_text, default_prompt_text,
                               std::move(dialog_callback));
  }

  bool KeepsDialogsWhenHidden() override { return true; }
  bool RunsBeforeUnloadDialogs() override { return true; }

  base::WeakPtr<javascript_dialogs::TabModalDialogView>
  CreateBeforeUnloadDialog(content::WebContents* web_contents,
                           bool is_reload,
                           content::JavaScriptDialogManager::DialogClosedCallback
                               dialog_callback) override {
    return TabModalDialog::Run(contents_,
                               ECJavaScriptDialogTypeBeforeUnload,
                               std::u16string(), std::u16string(),
                               std::move(dialog_callback));
  }

  void WillRunDialog() override {}
  void DidCloseDialog() override {}
  void SetTabNeedsAttention(bool attention) override {}
  bool IsWebContentsForemost() override { return true; }
  bool IsApp() override { return false; }
  bool CanShowModalUI() override { return true; }

 private:
  const raw_ptr<content::WebContents> contents_;
};

// An HTTP Basic or Digest challenge, asked of the web contents' delegate in
// place of Chrome's Views dialog (patches/0031). The answer is posted, because
// answering ends the handler, which Chrome may still be building.
class LoginPrompt : public LoginHandler {
 public:
  LoginPrompt(const net::AuthChallengeInfo& auth_info,
              content::WebContents* web_contents,
              content::LoginDelegate::LoginAuthRequiredCallback callback)
      : LoginHandler(auth_info, web_contents, std::move(callback)) {}
  ~LoginPrompt() override { CloseDialog(); }

 private:
  // Without the method the request is cancelled and the page shows the
  // server's response.
  bool BuildViewImpl(const std::u16string& authority,
                     const std::u16string& explanation,
                     LoginModelData* login_model_data) override {
    ECWebContents* owner = [ECWebContents fromContents:web_contents()];
    if (![owner.delegate respondsToSelector:@selector
                         (webContents:requestsCredentialForHost:
                               completionHandler:)]) {
      return false;
    }
    owner_ = owner;
    base::WeakPtr<LoginHandler> weak = GetWeakPtr();
    [owner_.delegate webContents:owner_
        requestsCredentialForHost:base::SysUTF8ToNSString(
                                      auth_info().challenger.host())
                completionHandler:^(NSString* user, NSString* password) {
                  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
                      FROM_HERE,
                      base::BindOnce(&LoginPrompt::Answer, weak,
                                     user ? std::optional<std::u16string>(
                                                base::SysNSStringToUTF16(user))
                                          : std::nullopt,
                                     base::SysNSStringToUTF16(password)));
                }];
    return true;
  }

  void CloseDialog() override {
    if ([owner_.delegate respondsToSelector:@selector
                         (webContentsDidDismissCredentialRequest:)]) {
      [owner_.delegate webContentsDidDismissCredentialRequest:owner_];
    }
    owner_ = nil;
  }

  static void Answer(base::WeakPtr<LoginHandler> handler,
                     std::optional<std::u16string> user,
                     const std::u16string& password) {
    if (!handler) {
      return;
    }
    user ? handler->SetAuth(*user, password)
         : handler->CancelAuth(/*notify_others=*/true);
  }

  __weak ECWebContents* owner_;
};

// Chrome's app-modal dialogs, which pages outside tabs (an extension's) use
// for every dialog. A web contents the bridge wrapped asks its delegate; any
// other gets Chrome's own dialog, as before.
class AppModalDialog : public javascript_dialogs::AppModalDialogView {
 public:
  explicit AppModalDialog(
      std::unique_ptr<javascript_dialogs::AppModalDialogController> controller)
      : controller_(std::move(controller)) {}

  void ShowAppModalDialog() override {
    showing_ = true;
    ECWebContents* owner =
        [ECWebContents fromContents:controller_->web_contents()];
    // Without the method, alerts and leave-page confirmations go ahead, and
    // confirms and prompts are declined.
    if (![owner.delegate
            respondsToSelector:@selector
            (webContents:runJavaScriptDialog:message:defaultText:
                completionHandler:)]) {
      bool proceeds = controller_->is_before_unload_dialog() ||
                      controller_->javascript_dialog_type() ==
                          content::JAVASCRIPT_DIALOG_TYPE_ALERT;
      Finish(proceeds, std::u16string());
      return;
    }
    ECJavaScriptDialogType type =
        controller_->is_before_unload_dialog()
            ? ECJavaScriptDialogTypeBeforeUnload
            : static_cast<ECJavaScriptDialogType>(
                  controller_->javascript_dialog_type());
    base::WeakPtr<AppModalDialog> weak_dialog = weak_factory_.GetWeakPtr();
    [owner.delegate webContents:owner
            runJavaScriptDialog:type
                        message:controller_->is_before_unload_dialog()
                                    ? @""
                                    : base::SysUTF16ToNSString(
                                          controller_->message_text())
                    defaultText:base::SysUTF16ToNSString(
                                    controller_->default_prompt_text())
              completionHandler:^(BOOL accepted, NSString* text) {
                if (weak_dialog) {
                  weak_dialog->Finish(accepted,
                                      base::SysNSStringToUTF16(text));
                }
              }];
  }

  void ActivateAppModalDialog() override {}

  // The manager withdrew the dialog; it expects OnClose before this returns.
  void CloseAppModalDialog() override {
    ECWebContents* owner =
        [ECWebContents fromContents:controller_->web_contents()];
    if ([owner.delegate respondsToSelector:@selector
                        (webContentsDidDismissJavaScriptDialog:)]) {
      [owner.delegate webContentsDidDismissJavaScriptDialog:owner];
    }
    controller_->OnClose();
    delete this;
  }

  void AcceptAppModalDialog() override {
    Finish(true, controller_->default_prompt_text());
  }

  void CancelAppModalDialog() override { Finish(false, std::u16string()); }

  bool IsShowing() const override { return showing_; }

 private:
  ~AppModalDialog() override = default;

  void Finish(bool accepted, const std::u16string& text) {
    accepted ? controller_->OnAccept(text, /*suppress_js_messages=*/false)
             : controller_->OnCancel(/*suppress_js_messages=*/false);
    delete this;
  }

  std::unique_ptr<javascript_dialogs::AppModalDialogController> controller_;
  bool showing_ = false;
  base::WeakPtrFactory<AppModalDialog> weak_factory_{this};
};

// Finds the ECWebContents of a web contents. It keeps a wrapper the bridge
// made for Chrome alive as long as the web contents, and lets a wrapper the
// shell made go when the shell does.
class Owner : public base::SupportsUserData::Data {
 public:
  static constexpr char kKey[] = "ECWebContents";
  Owner(ECWebContents* owner, bool keeps) : owner_(owner) {
    if (keeps) {
      kept_ = owner;
    }
  }
  __weak ECWebContents* owner_;
  ECWebContents* kept_;
};

// Asks for a new window instead of following a link to another site, for
// tabs with opensLinksToOtherSitesInNewWindow.
class OtherSiteLinkThrottle : public content::NavigationThrottle {
 public:
  using content::NavigationThrottle::NavigationThrottle;

  static void MaybeCreateAndAdd(content::NavigationThrottleRegistry& registry) {
    content::NavigationHandle& handle = registry.GetNavigationHandle();
    ECWebContents* owner = [ECWebContents fromContents:handle.GetWebContents()];
    const GURL& from = handle.GetWebContents()->GetLastCommittedURL();
    if (owner.opensLinksToOtherSitesInNewWindow &&
        handle.IsInPrimaryMainFrame() && handle.IsRendererInitiated() &&
        handle.HasUserGesture() &&
        ui::PageTransitionCoreTypeIs(handle.GetPageTransition(),
                                     ui::PAGE_TRANSITION_LINK) &&
        from.SchemeIsHTTPOrHTTPS() && handle.GetURL().SchemeIsHTTPOrHTTPS() &&
        !net::registry_controlled_domains::SameDomainOrHost(
            from, handle.GetURL(),
            net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES)) {
      registry.AddThrottle(std::make_unique<OtherSiteLinkThrottle>(registry));
    }
  }

  ThrottleCheckResult WillStartRequest() override {
    ECWebContents* owner =
        [ECWebContents fromContents:navigation_handle()->GetWebContents()];
    [owner requestNewWindowWithURL:navigation_handle()->GetURL()
                       disposition:WindowOpenDisposition::kNewWindow
                       userGesture:navigation_handle()->HasUserGesture()];
    return CANCEL_AND_IGNORE;
  }

  const char* GetNameForLogging() override { return "OtherSiteLinkThrottle"; }
};

// Asks the shell whether a navigation the user started should be made
// elsewhere, before its request leaves, and cancels it if so. Redirects are
// not asked about.
class HandoffThrottle : public content::NavigationThrottle {
 public:
  using content::NavigationThrottle::NavigationThrottle;

  static void MaybeCreateAndAdd(content::NavigationThrottleRegistry& registry) {
    content::NavigationHandle& handle = registry.GetNavigationHandle();
    ECWebContents* owner = [ECWebContents fromContents:handle.GetWebContents()];
    bool user_started =
        (!handle.IsRendererInitiated() || handle.HasUserGesture()) &&
        handle.GetReloadType() == content::ReloadType::NONE &&
        !handle.IsHistory() &&
        handle.GetRestoreType() == content::RestoreType::kNotRestored;
    if ([owner.delegate respondsToSelector:@selector
                        (webContents:shouldHandOffNavigation:)] &&
        handle.IsInPrimaryMainFrame() && !handle.IsSameDocument() &&
        handle.GetURL().SchemeIsHTTPOrHTTPS() && user_started) {
      registry.AddThrottle(std::make_unique<HandoffThrottle>(registry));
    }
  }

  ThrottleCheckResult WillStartRequest() override {
    content::NavigationHandle* handle = navigation_handle();
    ECWebContents* owner = [ECWebContents fromContents:handle->GetWebContents()];
    NSMutableURLRequest* request =
        [NSMutableURLRequest requestWithURL:net::NSURLWithGURL(handle->GetURL())];
    if (handle->IsPost()) {
      request.HTTPMethod = @"POST";
      NSMutableData* body = [NSMutableData data];
      if (scoped_refptr<network::ResourceRequestBody> post =
              handle->GetPostData()) {
        for (const network::DataElement& element : *post->elements()) {
          if (const auto* bytes =
                  element.TryAs<network::DataElementBytes>()) {
            [body appendBytes:bytes->bytes().data()
                       length:bytes->bytes().size()];
          }
        }
      }
      request.HTTPBody = body;
      if (std::optional<std::string> type =
              handle->GetRequestHeaders().GetHeader(
                  net::HttpRequestHeaders::kContentType)) {
        [request setValue:base::SysUTF8ToNSString(*type)
            forHTTPHeaderField:@"Content-Type"];
      }
    }
    const GURL& referrer = handle->GetReferrer().url;
    if (referrer.is_valid()) {
      [request setValue:base::SysUTF8ToNSString(referrer.spec())
          forHTTPHeaderField:@"Referer"];
    }
    return [owner.delegate webContents:owner shouldHandOffNavigation:request]
               ? CANCEL_AND_IGNORE
               : PROCEED;
  }

  const char* GetNameForLogging() override { return "HandoffThrottle"; }
};

// Passes a message object's string messages from one frame to the delegate,
// on a later turn of the main thread, so the delegate may close the web
// contents.
class MessageHost : public js_injection::WebMessageHost {
 public:
  MessageHost(ECWebContents* owner, NSString* name, NSURL* origin,
              bool main_frame)
      : owner_(owner), name_(name), origin_(origin), main_frame_(main_frame) {}

  void OnPostMessage(std::unique_ptr<js_injection::WebMessage> message) override {
    const std::u16string* text = std::get_if<std::u16string>(&message->message);
    if (!text) {
      return;
    }
    __weak ECWebContents* weak_owner = owner_;
    NSString* body = base::SysUTF16ToNSString(*text);
    NSString* name = name_;
    NSURL* origin = origin_;
    BOOL main_frame = main_frame_;
    dispatch_async(dispatch_get_main_queue(), ^{
      ECWebContents* owner = weak_owner;
      if (owner.contents &&
          [owner.delegate respondsToSelector:@selector
                          (webContents:didReceiveMessage:fromObject:origin:
                                 mainFrame:)]) {
        [owner.delegate webContents:owner
                  didReceiveMessage:body
                         fromObject:name
                             origin:origin
                          mainFrame:main_frame];
      }
    });
  }

 private:
  __weak ECWebContents* owner_;
  NSString* name_;
  NSURL* origin_;
  bool main_frame_;
};

// Makes the host of a message object for each frame that uses it.
class MessageHostFactory : public js_injection::WebMessageHostFactory {
 public:
  MessageHostFactory(ECWebContents* owner, NSString* name)
      : owner_(owner), name_(name) {}

  std::unique_ptr<js_injection::WebMessageHost> CreateHost(
      const std::string& top_level_origin_string,
      const std::string& origin_string,
      bool is_main_frame,
      js_injection::WebMessageReplyProxy* proxy) override {
    // js_injection names opaque and local origins "null".
    NSURL* origin =
        origin_string == "null"
            ? nil
            : [NSURL URLWithString:base::SysUTF8ToNSString(origin_string)];
    return std::make_unique<MessageHost>(owner_, name_, origin, is_main_frame);
  }

 private:
  __weak ECWebContents* owner_;
  NSString* name_;
};

// The other-site throttle comes first, so Peek keeps priority.
void AddNavigationThrottles(content::NavigationThrottleRegistry& registry) {
  OtherSiteLinkThrottle::MaybeCreateAndAdd(registry);
  HandoffThrottle::MaybeCreateAndAdd(registry);
}

// Asks the shell before a page opens another app, in place of Chrome's
// web-modal dialog, which has no host in our tabs (patches/0012). Without the
// delegate method, or for a web contents that is not an ECWebContents, the app
// is not opened.
void AskToOpenExternalApp(const GURL& url,
                          content::WebContents* web_contents,
                          const std::optional<url::Origin>& initiating_origin,
                          content::WeakDocumentPtr initiator_document,
                          const std::u16string& program_name) {
  ECWebContents* owner = [ECWebContents fromContents:web_contents];
  if (![owner.delegate
          respondsToSelector:@selector
          (webContents:requestsOpeningURL:inApplicationNamed:fromOrigin:
              completionHandler:)]) {
    return;
  }
  base::WeakPtr<content::WebContents> contents = web_contents->GetWeakPtr();
  // Taken by the first answer, so the app opens at most once.
  auto document = std::make_shared<std::optional<content::WeakDocumentPtr>>(
      std::move(initiator_document));
  NSURL* origin = initiating_origin && !initiating_origin->opaque()
                      ? net::NSURLWithGURL(initiating_origin->GetURL())
                      : nil;
  [owner.delegate webContents:owner
           requestsOpeningURL:net::NSURLWithGURL(url)
           inApplicationNamed:base::SysUTF16ToNSString(program_name)
                   fromOrigin:origin
            completionHandler:^(BOOL allow) {
              if (!allow || !contents || !document->has_value()) {
                return;
              }
              content::WeakDocumentPtr initiator = std::move(**document);
              document->reset();
              ExternalProtocolHandler::LaunchUrlWithoutSecurityCheck(
                  url, contents.get(), std::move(initiator));
            }];
}

// Offers the shell a card Chrome found in a submitted form, in place of
// Chrome's save card bubble, which needs a tab interface our tabs lack
// (patches/0015). An offer Chrome would show only as an icon, one from a page
// that is not secure, and one the shell cannot take are dropped unanswered,
// which Chrome records as nothing.
void OfferToSaveCard(
    content::WebContents* web_contents,
    const autofill::CreditCard& card,
    autofill::payments::PaymentsAutofillClient::SaveCreditCardOptions options,
    autofill::payments::PaymentsAutofillClient::LocalSaveCardPromptCallback
        callback) {
  using Client = autofill::payments::PaymentsAutofillClient;
  ECWebContents* owner = [ECWebContents fromContents:web_contents];
  if (!options.show_prompt ||
      !autofill::ContentAutofillClient::FromWebContents(web_contents)
           ->IsContextSecure() ||
      ![owner.delegate respondsToSelector:@selector
                       (webContents:offersToSaveCard:completionHandler:)]) {
    return;
  }
  ECCardOffer* offer = [[ECCardOffer alloc]
          initWithCard:card
      securityCodeOnly:options.card_save_type ==
                       Client::CardSaveType::kCvcSaveOnly];
  // Taken by the first answer; Ignore destroys it unrun.
  auto decision =
      std::make_shared<Client::LocalSaveCardPromptCallback>(std::move(callback));
  [owner.delegate webContents:owner
             offersToSaveCard:offer
            completionHandler:^(ECCardOfferAnswer answer) {
              if (!*decision) {
                return;
              }
              switch (answer) {
                case ECCardOfferAnswerSave:
                  std::move(*decision).Run(
                      Client::SaveCardOfferUserDecision::kAccepted);
                  break;
                case ECCardOfferAnswerDecline:
                  std::move(*decision).Run(
                      Client::SaveCardOfferUserDecision::kDeclined);
                  break;
                case ECCardOfferAnswerIgnore:
                  decision->Reset();
                  break;
              }
            }];
}

}  // namespace

@implementation ECCardOffer

@synthesize network = _network;
@synthesize lastFourDigits = _lastFourDigits;
@synthesize securityCodeOnly = _securityCodeOnly;

- (instancetype)initWithCard:(const autofill::CreditCard&)card
            securityCodeOnly:(BOOL)securityCodeOnly {
  if ((self = [super init])) {
    _network = base::SysUTF16ToNSString(card.NetworkForDisplay());
    _lastFourDigits = base::SysUTF16ToNSString(card.LastFourDigits());
    _securityCodeOnly = securityCodeOnly;
  }
  return self;
}

@end

@implementation ECContextMenu {
  content::GlobalRenderFrameHostId _frame;
  std::unique_ptr<content::ContextMenuParams> _menuParams;
}

- (instancetype)initWithFrame:(content::RenderFrameHost&)frame
                       params:(const content::ContextMenuParams&)params {
  if ((self = [super init])) {
    _frame = frame.GetGlobalId();
    _menuParams = std::make_unique<content::ContextMenuParams>(params);
  }
  return self;
}

- (NSURL*)linkURL {
  return _menuParams->link_url.is_empty()
             ? nil
             : net::NSURLWithGURL(_menuParams->link_url);
}

- (NSString*)linkText {
  return base::SysUTF16ToNSString(_menuParams->link_text);
}

- (NSURL*)imageURL {
  bool image =
      _menuParams->media_type == blink::mojom::ContextMenuDataMediaType::kImage;
  return image ? net::NSURLWithGURL(_menuParams->src_url) : nil;
}

- (NSString*)selectionText {
  return base::SysUTF16ToNSString(_menuParams->selection_text);
}

- (BOOL)isEditable {
  return _menuParams->is_editable;
}

- (ECEditFlags)editFlags {
  return _menuParams->edit_flags;
}

- (NSWritingDirection)writingDirection {
  int checked = blink::ContextMenuData::kCheckableMenuItemChecked;
  if (_menuParams->writing_direction_left_to_right & checked) {
    return NSWritingDirectionLeftToRight;
  }
  if (_menuParams->writing_direction_right_to_left & checked) {
    return NSWritingDirectionRightToLeft;
  }
  return NSWritingDirectionNatural;
}

- (content::Referrer)referrerFor:(const GURL&)url {
  return content::Referrer::SanitizeForRequest(
      url,
      content::Referrer(_menuParams->frame_url, _menuParams->referrer_policy));
}

// As Chrome's "Save link as...".
- (void)saveLink {
  content::RenderFrameHost* frame = content::RenderFrameHost::FromID(_frame);
  if (!frame) {
    return;
  }
  auto download = frame->CreateDownloadUrlParameters(
      _menuParams->link_url,
      net::DefineNetworkTrafficAnnotation("engine_core_save_link", R"(
        semantics {
          sender: "Save Link As"
          description: "Saving a link's target to a local file."
          trigger: "The user chose Save Link As in the context menu."
          data: "None."
          destination: WEBSITE
        }
        policy {
          cookies_allowed: YES
          cookies_store: "user"
          setting: "This feature cannot be disabled by settings."
          policy_exception_justification: "Not implemented."
        })"));
  content::Referrer referrer = [self referrerFor:_menuParams->link_url];
  download->set_referrer(referrer.url);
  download->set_referrer_policy(
      content::Referrer::ReferrerPolicyForUrlRequest(referrer.policy));
  download->set_referrer_encoding(_menuParams->frame_charset);
  download->set_suggested_name(_menuParams->suggested_filename);
  download->set_prompt(true);
  download->set_download_source(download::DownloadSource::CONTEXT_MENU);
  frame->GetBrowserContext()->GetDownloadManager()->DownloadUrl(
      std::move(download));
}

// As Chrome's "Save image as...".
- (void)saveImage {
  content::RenderFrameHost* frame = content::RenderFrameHost::FromID(_frame);
  if (!frame) {
    return;
  }
  if (_menuParams->src_url.is_empty()) {
    frame->SaveImageAt(_menuParams->x, _menuParams->y);
    return;
  }
  content::WebContents::FromRenderFrameHost(frame)->SaveFrameWithHeaders(
      _menuParams->src_url, [self referrerFor:_menuParams->src_url],
      std::string(), _menuParams->suggested_filename, frame,
      /*is_subresource=*/true);
}

- (void)copyImage {
  if (content::RenderFrameHost* frame =
          content::RenderFrameHost::FromID(_frame)) {
    frame->CopyImageAt(_menuParams->x, _menuParams->y);
  }
}

- (void)inspect {
  if (content::RenderFrameHost* frame =
          content::RenderFrameHost::FromID(_frame)) {
    DevToolsWindow::InspectElement(frame, _menuParams->x, _menuParams->y);
  }
}

- (void)lookUp {
  content::RenderFrameHost* frame = content::RenderFrameHost::FromID(_frame);
  if (frame && frame->GetRenderWidgetHost()->GetView()) {
    frame->GetRenderWidgetHost()->GetView()->ShowDefinitionForSelection();
  }
}

- (void)setWritingDirection:(NSWritingDirection)direction {
  content::RenderFrameHost* frame = content::RenderFrameHost::FromID(_frame);
  if (!frame) {
    return;
  }
  frame->GetRenderWidgetHost()->UpdateTextDirection(
      direction == NSWritingDirectionRightToLeft ? base::i18n::RIGHT_TO_LEFT
                                                 : base::i18n::LEFT_TO_RIGHT);
  frame->GetRenderWidgetHost()->NotifyTextDirection();
}

@end

@implementation ECNavigationEntry

@synthesize URL = _URL;
@synthesize title = _title;
@synthesize index = _index;
@synthesize offset = _offset;

// nil for an entry whose URL has no NSURL form.
- (instancetype)initWithEntry:(content::NavigationEntry*)entry
                        index:(NSInteger)index
                       offset:(NSInteger)offset {
  if ((self = [super init])) {
    _URL = net::NSURLWithGURL(entry->GetVirtualURL());
    if (!_URL) {
      return nil;
    }
    _title = base::SysUTF16ToNSString(entry->GetTitleForDisplay());
    _index = index;
    _offset = offset;
  }
  return self;
}

@end

@implementation ECWebContents {
  ECBrowserContext* _context;
  std::unique_ptr<WebContentsDelegateBridge> _bridge;
  // Owned by its tab, in the strip of one of the context's browsers, or by
  // this once quitting has destroyed the browsers.
  raw_ptr<content::WebContents> _contents;
  std::unique_ptr<content::WebContents> _keptContents;
  BOOL _attached;
  // The main-world scripts and message objects, made on first use.
  std::unique_ptr<js_injection::JsCommunicationHost> _scriptHost;
  NSMutableArray<NSString*>* _documentStartScripts;
  NSMutableArray<NSString*>* _messageObjectNames;
  // Kept past close, so the view outlives the web contents, detached and
  // empty.
  NSView* _view;
}

@synthesize delegate = _delegate;
@synthesize opensLinksToOtherSitesInNewWindow =
    _opensLinksToOtherSitesInNewWindow;

+ (void)initialize {
  if (self == [ECWebContents class]) {
    SetEngineCoreNavigationThrottles(&AddNavigationThrottles);
    ExternalProtocolHandler::SetShowDialogCallback(
        base::BindRepeating(&AskToOpenExternalApp));
    autofill::payments::ChromePaymentsAutofillClient::
        SetShowSaveCreditCardLocallyCallback(
            base::BindRepeating(&OfferToSaveCard));
  }
}

+ (ECWebContents*)fromContents:(content::WebContents*)contents {
  Owner* owner = static_cast<Owner*>(contents->GetUserData(Owner::kKey));
  return owner ? owner->owner_ : nil;
}

- (content::WebContents*)contents {
  return _contents;
}

- (ECBrowserContext*)browserContext {
  return _context;
}

- (instancetype)initWithContext:(ECBrowserContext*)context
                       contents:(content::WebContents*)contents
                          keeps:(BOOL)keeps {
  if ((self = [super init])) {
    _context = context;
    _contents = contents;
    _documentStartScripts = [NSMutableArray array];
    _messageObjectNames = [NSMutableArray array];
    _bridge = std::make_unique<WebContentsDelegateBridge>(self);
    _contents->SetUserData(Owner::kKey, std::make_unique<Owner>(self, keeps));
    [context.webContents addObject:self];
    _view = _contents->GetNativeView().GetNativeNSView();
    _bridge->Observe(_contents);
  }
  return self;
}

// A page in the context's hidden window until the shell puts it in one of
// its windows.
- (instancetype)initWithBrowserContext:(ECBrowserContext*)context {
  if (!context.hiddenWindow.browser) {
    return nil;
  }
  std::unique_ptr<content::WebContents> contents =
      content::WebContents::Create(
          content::WebContents::CreateParams(context.profile));
  content::WebContents* raw = contents.get();
  if ((self = [self initWithContext:context contents:raw keeps:NO])) {
    [context.hiddenWindow appendContents:std::move(contents)];
    [self attachToTab];
  }
  return self;
}

+ (ECWebContents*)wrapContents:(content::WebContents*)contents
                        opener:(ECWebContents*)opener
                       context:(ECBrowserContext*)context {
  ECWebContents* tab = [[ECWebContents alloc] initWithContext:context
                                                     contents:contents
                                                        keeps:YES];
  if (opener) {
    tab.delegate = opener.delegate;
    for (NSString* script in opener->_documentStartScripts) {
      [tab addDocumentStartScript:script];
    }
    for (NSString* name in opener->_messageObjectNames) {
      [tab addMessageObjectNamed:name];
    }
  }
  return tab;
}

// The tab's features exist once it is a tab. Memory pressure discards no
// tab, as before the tabs were in browsers: a discard replaces the web
// contents and the view the shell shows.
- (void)attachToTab {
  if (_attached || !_contents) {
    return;
  }
  _attached = YES;
  // The manager's only seam for a prompt other than Chrome's bubble.
  permissions::PermissionRequestManager::FromWebContents(_contents)
      ->set_view_factory_for_testing(base::BindRepeating(
          &WebContentsDelegateBridge::CreatePermissionPrompt,
          base::Unretained(_bridge.get())));
  zoom::ZoomController::FromWebContents(_contents)->AddObserver(_bridge.get());
  find_in_page::FindTabHelper::FromWebContents(_contents)->AddObserver(
      _bridge.get());
  favicon::ContentFaviconDriver::FromWebContents(_contents)->AddObserver(
      _bridge.get());
  resource_coordinator::TabLifecycleUnitExternal::FromWebContents(_contents)
      ->SetAutoDiscardable(false);
}

- (ECWindow*)window {
  if (!_contents) {
    return nil;
  }
  tabs::TabInterface* tab = tabs::TabInterface::MaybeGetFromContents(_contents);
  EngineBrowserWindow* window =
      tab ? EngineBrowserWindow::From(tab->GetBrowserWindowInterface())
          : nullptr;
  return window && !window->hidden() ? window->owner() : nil;
}

// A web contents the shell let go of without closing it closes here, so
// that its destruction reports nothing to a delegate.
- (void)dealloc {
  [self close];
}

- (NSView*)view {
  return _view;
}

- (NSURL*)URL {
  return _contents ? net::NSURLWithGURL(_contents->GetLastCommittedURL())
                   : nil;
}

- (NSString*)title {
  return _contents ? base::SysUTF16ToNSString(_contents->GetTitle()) : @"";
}

- (NSImage*)favicon {
  if (!_contents) {
    return nil;
  }
  favicon::ContentFaviconDriver* driver =
      favicon::ContentFaviconDriver::FromWebContents(_contents.get());
  return driver->FaviconIsValid() ? driver->GetFavicon().ToNSImage() : nil;
}

- (BOOL)isLoading {
  return _contents && _contents->IsLoading();
}

- (double)loadProgress {
  return _contents ? _contents->GetLoadProgress() : 0;
}

- (BOOL)canGoBack {
  return _contents && _contents->GetController().CanGoBack();
}

- (BOOL)canGoForward {
  return _contents && _contents->GetController().CanGoForward();
}

// The entries from the current one (the pending one during a history
// navigation, as Chrome's BackForwardMenuModel) in `step`'s direction,
// nearest first.
- (NSArray<ECNavigationEntry*>*)entriesStepping:(int)step {
  NSMutableArray<ECNavigationEntry*>* entries = [NSMutableArray array];
  if (!_contents) {
    return entries;
  }
  content::NavigationController& controller = _contents->GetController();
  int current = controller.GetCurrentEntryIndex();
  for (int index = current + step; index >= 0 &&
                                   index < controller.GetEntryCount();
       index += step) {
    content::NavigationEntry* entry = controller.GetEntryAtIndex(index);
    if (entry->IsInitialEntry()) {
      continue;
    }
    ECNavigationEntry* item =
        [[ECNavigationEntry alloc] initWithEntry:entry
                                           index:index
                                          offset:index - current];
    if (item) {
      [entries addObject:item];
    }
  }
  return entries;
}

- (NSArray<ECNavigationEntry*>*)backEntries {
  return [self entriesStepping:-1];
}

- (NSArray<ECNavigationEntry*>*)forwardEntries {
  return [self entriesStepping:1];
}

- (void)goToOffset:(NSInteger)offset {
  if (_contents && _contents->GetController().CanGoToOffset(offset)) {
    _contents->GetController().GoToOffset(offset);
  }
}

- (void)goToEntry:(ECNavigationEntry*)entry {
  if (_contents && entry.index >= 0 &&
      entry.index < _contents->GetController().GetEntryCount()) {
    _contents->GetController().GoToIndex(entry.index);
  }
}

- (BOOL)isAudible {
  return _contents && _contents->IsCurrentlyAudible();
}

- (BOOL)isMuted {
  return _contents && _contents->IsAudioMuted();
}

- (void)setMuted:(BOOL)muted {
  if (_contents) {
    _contents->SetAudioMuted(muted);
  }
}

- (media_session::mojom::MediaSessionInfoPtr)mediaSessionInfo {
  return _contents ? content::MediaSession::Get(_contents.get())
                         ->GetMediaSessionInfoSync()
                   : nullptr;
}

- (BOOL)hasMediaSessionAction:(media_session::mojom::MediaSessionAction)action {
  if (!_contents) {
    return NO;
  }
  auto actions = content::MediaSession::Get(_contents.get())
                     ->GetMediaSessionActionsSync();
  return std::ranges::find(actions, action) != actions.end();
}

- (BOOL)sessionHasMedia {
  auto info = [self mediaSessionInfo];
  return info && info->state !=
                     media_session::mojom::MediaSessionInfo::SessionState::kInactive;
}

// The player the media session leaves out, while the session has none and the
// renderer still holds the player.
- (media::mojom::MediaPlayer*)playerOutsideSession {
  if (!_contents || [self sessionHasMedia] || !_bridge->player_) {
    return nullptr;
  }
  auto* observer = static_cast<content::WebContentsImpl*>(_contents.get())
                       ->media_web_contents_observer();
  if (!observer->IsMediaPlayerRemoteAvailable(*_bridge->player_)) {
    return nullptr;
  }
  return observer->GetMediaPlayerRemote(*_bridge->player_).get();
}

- (BOOL)hasMedia {
  return [self sessionHasMedia] || [self playerOutsideSession];
}

- (BOOL)isPlayingMedia {
  if ([self playerOutsideSession]) {
    return _bridge->player_playing_;
  }
  auto info = [self mediaSessionInfo];
  return info && info->playback_state ==
                     media_session::mojom::MediaPlaybackState::kPlaying;
}

- (BOOL)mediaHasVideo {
  using media_session::mojom::MediaAudioVideoState;
  if ([self playerOutsideSession]) {
    return _bridge->player_has_video_;
  }
  auto info = [self mediaSessionInfo];
  return info && info->audio_video_states &&
         std::ranges::any_of(*info->audio_video_states, [](auto state) {
           return state == MediaAudioVideoState::kVideoOnly ||
                  state == MediaAudioVideoState::kAudioVideo;
         });
}

- (BOOL)canGoToPreviousTrack {
  return [self hasMediaSessionAction:media_session::mojom::MediaSessionAction::
                                         kPreviousTrack];
}

- (BOOL)canGoToNextTrack {
  return [self
      hasMediaSessionAction:media_session::mojom::MediaSessionAction::kNextTrack];
}

- (void)playMedia {
  if (auto* player = [self playerOutsideSession]) {
    player->RequestPlay(/*triggered_by_user=*/true);
  } else if (_contents) {
    content::MediaSession::Get(_contents.get())
        ->Resume(content::MediaSession::SuspendType::kUI);
  }
}

- (void)pauseMedia {
  if (auto* player = [self playerOutsideSession]) {
    player->RequestPause(/*triggered_by_user=*/true);
  } else if (_contents) {
    content::MediaSession::Get(_contents.get())
        ->Suspend(content::MediaSession::SuspendType::kUI);
  }
}

- (void)previousTrack {
  if (_contents) {
    content::MediaSession::Get(_contents.get())->PreviousTrack();
  }
}

- (void)nextTrack {
  if (_contents) {
    content::MediaSession::Get(_contents.get())->NextTrack();
  }
}

// The media session asks the page's one player to enter, as Chrome's media
// controls do, which needs no user gesture.
- (void)enterPictureInPicture {
  if (!_contents || _contents->HasPictureInPictureVideo()) {
    return;
  }
  if (auto* player = [self playerOutsideSession]) {
    player->RequestEnterPictureInPicture(std::nullopt);
  } else {
    content::MediaSession::Get(_contents.get())->EnterPictureInPicture();
  }
}

- (void)exitPictureInPicture {
  if (_contents && _contents->HasPictureInPictureVideo()) {
    PictureInPictureWindowManager::GetInstance()->ExitPictureInPicture();
  }
}

- (NSWindow*)pictureInPictureWindow {
  if (!_contents || !_contents->HasPictureInPictureVideo()) {
    return nil;
  }
  auto* window = static_cast<VideoOverlayWindowViews*>(
      content::PictureInPictureWindowController::
          GetOrCreateVideoPictureInPictureController(_contents.get())
              ->GetWindowForTesting());
  return window ? window->GetNativeWindow().GetNativeNSWindow() : nil;
}

- (void)exitFullscreenResizingView:(BOOL)resizingView {
  if (_contents && _contents->IsFullscreen()) {
    _contents->ExitFullscreen(resizingView);
  }
}

- (BOOL)isSecure {
  return _contents && chrome_security_state::GetSecurityLevel(
                          _contents.get()) == security_state::SECURE;
}

- (NSString*)translationLanguage {
  if (!_contents) {
    return nil;
  }
  ChromeTranslateClient* client =
      ChromeTranslateClient::FromWebContents(_contents.get());
  if (!client->GetTranslateManager()->CanManuallyTranslate()) {
    return nil;
  }
  std::string source;
  std::string target;
  client->GetTranslateLanguages(_contents.get(), &source, &target);
  return base::SysUTF16ToNSString(l10n_util::GetDisplayNameForLocale(
      target, g_browser_process->GetApplicationLocale(), true));
}

// As Chrome's "Translate to" menu item.
- (void)translate {
  if (!_contents) {
    return;
  }
  ChromeTranslateClient::FromWebContents(_contents.get())
      ->GetTranslateManager()
      ->ShowTranslateUI(/*auto_translate=*/true, /*triggered_from_menu=*/true);
}

- (NSDictionary<NSString*, NSNumber*>*)sitePermissions {
  return _contents ? SitePermissions(_context.profile,
                                     _contents->GetLastCommittedURL())
                   : @{};
}

- (void)setSitePermission:(NSString*)permission allowed:(BOOL)allowed {
  if (_contents) {
    SetSitePermission(_context.profile, _contents->GetLastCommittedURL(),
                      permission, allowed);
  }
}

- (void)snapshot:(void (^)(NSImage*))completion {
  content::RenderWidgetHostView* view =
      _contents ? _contents->GetPrimaryMainFrame()->GetView() : nullptr;
  if (!view) {
    completion(nil);
    return;
  }
  view->CopyFromSurface(
      gfx::Rect(), gfx::Size(), base::Seconds(5),
      base::BindPostTaskToCurrentDefault(base::BindOnce(
          [](void (^completion)(NSImage*),
             const content::CopyFromSurfaceResult& result) {
            completion(result.has_value() && !result->bitmap.drawsNothing()
                           ? skia::SkBitmapToNSImage(result->bitmap)
                           : nil);
          },
          completion)));
}

- (void)evaluateJavaScript:(NSString*)script
                completion:(void (^)(NSString*))completion {
  content::RenderFrameHost* frame =
      _contents ? _contents->GetPrimaryMainFrame() : nullptr;
  if (!frame || !frame->IsRenderFrameLive()) {
    completion(nil);
    return;
  }
  frame->ExecuteJavaScriptInIsolatedWorld(
      base::SysNSStringToUTF16(script),
      base::BindOnce(
          [](void (^completion)(NSString*), base::Value value) {
            completion(value.is_string()
                           ? base::SysUTF8ToNSString(value.GetString())
                           : nil);
          },
          completion),
      ISOLATED_WORLD_ID_CHROME_INTERNAL);
}

- (js_injection::JsCommunicationHost*)scriptHost {
  if (!_scriptHost) {
    _scriptHost =
        std::make_unique<js_injection::JsCommunicationHost>(_contents.get());
  }
  return _scriptHost.get();
}

// A script added before is not added again, so a page Chrome made with its
// opener's scripts takes the shell's setup unchanged.
- (void)addDocumentStartScript:(NSString*)script {
  if (!_contents || [_documentStartScripts containsObject:script]) {
    return;
  }
  [_documentStartScripts addObject:script];
  [self scriptHost]->AddPersistentJavaScript(
      base::SysNSStringToUTF16(script),
      js_injection::mojom::DocumentInjectionTime::kDocumentStart, {"*"},
      content::ISOLATED_WORLD_ID_GLOBAL);
}

- (void)addMessageObjectNamed:(NSString*)name {
  if (!_contents || [_messageObjectNames containsObject:name]) {
    return;
  }
  [_messageObjectNames addObject:name];
  [self scriptHost]->AddWebMessageHostFactory(
      std::make_unique<MessageHostFactory>(self, name),
      base::SysNSStringToUTF16(name), {"*"},
      content::ISOLATED_WORLD_ID_GLOBAL);
}

// As Chrome's "Copy link to highlight", for the focused frame.
- (void)linkToHighlight:(void (^)(NSURL*))completion {
  content::RenderFrameHost* frame =
      _contents ? _contents->GetFocusedFrame() : nullptr;
  if (!frame) {
    completion(nil);
    return;
  }
  auto receiver =
      std::make_unique<mojo::Remote<blink::mojom::TextFragmentReceiver>>();
  frame->GetRemoteInterfaces()->GetInterface(
      receiver->BindNewPipeAndPassReceiver());
  auto* remote = receiver.get();
  GURL url = shared_highlighting::RemoveFragmentSelectorDirectives(
      _contents->GetLastCommittedURL());
  (*remote)->RequestSelectorForSelection(base::BindOnce(
      [](std::unique_ptr<mojo::Remote<blink::mojom::TextFragmentReceiver>>,
         const GURL& url, void (^completion)(NSURL*),
         const std::string& selector, shared_highlighting::LinkGenerationError,
         shared_highlighting::LinkGenerationReadyStatus) {
        completion(selector.empty() ? nil
                                    : net::NSURLWithGURL(
                                          shared_highlighting::AppendSelectors(
                                              url, {selector})));
      },
      std::move(receiver), url, completion));
}

- (void)savePage {
  if (_contents) {
    _contents->OnSavePage();
  }
}

- (void)print {
  if (_contents) {
    printing::StartBasicPrint(_contents.get());
  }
}

// The entries as Chrome's session service writes them: a format version,
// the count, the current index, then each entry's pickle.
- (NSData*)sessionState {
  if (!_contents) {
    return nil;
  }
  content::NavigationController& controller = _contents->GetController();
  if (controller.GetLastCommittedEntry()->IsInitialEntry()) {
    return nil;
  }
  base::Pickle pickle;
  pickle.WriteInt(kSessionStateVersion);
  pickle.WriteInt(controller.GetEntryCount());
  pickle.WriteInt(controller.GetLastCommittedEntryIndex());
  for (int index = 0; index < controller.GetEntryCount(); ++index) {
    sessions::ContentSerializedNavigationBuilder::FromNavigationEntry(
        index, controller.GetEntryAtIndex(index))
        .WriteToPickle(kSessionEntryMaxSize, &pickle);
  }
  return [NSData dataWithBytes:pickle.data() length:pickle.size()];
}

- (BOOL)restoreSessionState:(NSData*)state {
  if (!_contents) {
    return NO;
  }
  content::NavigationController& controller = _contents->GetController();
  if (!controller.GetLastCommittedEntry()->IsInitialEntry() ||
      controller.GetPendingEntry()) {
    return NO;
  }
  base::Pickle pickle =
      base::Pickle::WithUnownedBuffer(base::apple::NSDataToSpan(state));
  base::PickleIterator iterator(pickle);
  int version = 0;
  int count = 0;
  int selected = 0;
  if (!iterator.ReadInt(&version) || version != kSessionStateVersion ||
      !iterator.ReadInt(&count) || !iterator.ReadInt(&selected) ||
      count <= 0 || selected < 0 || selected >= count) {
    return NO;
  }
  std::vector<sessions::SerializedNavigationEntry> serialized;
  for (int i = 0; i < count; ++i) {
    serialized.emplace_back();
    if (!serialized.back().ReadFromPickle(&iterator)) {
      return NO;
    }
  }
  std::vector<std::unique_ptr<content::NavigationEntry>> entries =
      sessions::ContentSerializedNavigationBuilder::ToNavigationEntries(
          serialized, _context.profile);
  controller.Restore(selected, content::RestoreType::kRestored, &entries);
  return YES;
}

- (void)loadIfNeeded {
  if (_contents) {
    _contents->GetController().LoadIfNecessary();
  }
}

- (void)requestNewWindowWithURL:(const GURL&)url
                    disposition:(WindowOpenDisposition)disposition
                    userGesture:(BOOL)userGesture {
  ECWindowOpenDisposition kind = ECWindowOpenDispositionNewForegroundTab;
  if (disposition == WindowOpenDisposition::kNewBackgroundTab) {
    kind = ECWindowOpenDispositionNewBackgroundTab;
  } else if (disposition == WindowOpenDisposition::kNewWindow) {
    kind = ECWindowOpenDispositionNewWindow;
  } else if (disposition == WindowOpenDisposition::kNewPopup) {
    kind = ECWindowOpenDispositionNewPopup;
  }
  NSURL* URL = net::NSURLWithGURL(url);
  if ([_delegate respondsToSelector:@selector
                 (webContents:requestsNewWindowWithURL:disposition:
                     modifierFlags:)]) {
    [_delegate webContents:self
        requestsNewWindowWithURL:URL
                     disposition:kind
                   modifierFlags:userGesture && _bridge
                                     ? _bridge->recent_modifier_flags()
                                     : 0];
    return;
  }
  [_delegate webContents:self requestsNewWindowWithURL:URL disposition:kind];
}

- (void)loadURL:(NSURL*)url {
  if (!_contents) {
    return;
  }
  _contents->GetController().LoadURL(net::GURLWithNSURL(url),
                                     content::Referrer(),
                                     ui::PAGE_TRANSITION_TYPED, std::string());
}

// A link the user followed (a browser-initiated link transition), so the
// handoff throttle asks about it.
- (void)loadRequest:(NSURLRequest*)request {
  if (!_contents) {
    return;
  }
  content::NavigationController::LoadURLParams params(
      net::GURLWithNSURL(request.URL));
  params.transition_type = ui::PAGE_TRANSITION_LINK;
  if (NSString* referrer = [request valueForHTTPHeaderField:@"Referer"]) {
    params.referrer =
        content::Referrer(GURL(base::SysNSStringToUTF8(referrer)),
                          network::mojom::ReferrerPolicy::kDefault);
  }
  if ([request.HTTPMethod isEqualToString:@"POST"]) {
    params.load_type = content::NavigationController::LOAD_TYPE_HTTP_POST;
    params.post_data = network::ResourceRequestBody::CreateFromCopyOfBytes(
        base::apple::NSDataToSpan(request.HTTPBody ?: [NSData data]));
    if (NSString* type = [request valueForHTTPHeaderField:@"Content-Type"]) {
      params.extra_headers = std::string(net::HttpRequestHeaders::kContentType) +
                             ": " + base::SysNSStringToUTF8(type);
    }
  }
  _contents->GetController().LoadURLWithParams(params);
}

- (void)goBack {
  if (self.canGoBack) {
    _contents->GetController().GoBack();
  }
}

- (void)goForward {
  if (self.canGoForward) {
    _contents->GetController().GoForward();
  }
}

- (void)reload {
  if (_contents) {
    _contents->GetController().Reload(content::ReloadType::NORMAL, true);
  }
}

- (void)reloadBypassingCache {
  if (_contents) {
    _contents->GetController().Reload(content::ReloadType::BYPASSING_CACHE,
                                      true);
  }
}

- (void)stop {
  if (_contents) {
    _contents->Stop();
  }
}

- (NSInteger)zoomPercent {
  return _contents ? zoom::ZoomController::FromWebContents(_contents.get())
                         ->GetZoomPercent()
                   : 100;
}

- (void)zoomIn {
  if (_contents) {
    zoom::PageZoom::Zoom(_contents.get(), content::PAGE_ZOOM_IN);
  }
}

- (void)zoomOut {
  if (_contents) {
    zoom::PageZoom::Zoom(_contents.get(), content::PAGE_ZOOM_OUT);
  }
}

- (void)resetZoom {
  if (_contents) {
    zoom::PageZoom::Zoom(_contents.get(), content::PAGE_ZOOM_RESET);
  }
}

// Detaches the bridge before the web contents goes: destruction reports
// navigation state changes and observer callbacks, which must not reach the
// shell.
- (void)detach {
  [_view removeFromSuperview];
  _bridge->Observe(nullptr);
  // A kept web contents may have lost the helpers with its tab.
  if (_attached) {
    if (auto* zoom = zoom::ZoomController::FromWebContents(_contents)) {
      zoom->RemoveObserver(_bridge.get());
    }
    if (auto* find = find_in_page::FindTabHelper::FromWebContents(_contents)) {
      find->RemoveObserver(_bridge.get());
    }
    if (auto* favicon =
            favicon::ContentFaviconDriver::FromWebContents(_contents)) {
      favicon->RemoveObserver(_bridge.get());
    }
  }
  _scriptHost.reset();
  _contents = nullptr;
  _bridge.reset();
}

// Deletes the tab, with no unload handlers and no recently closed entry, as
// before the tabs were in browsers.
- (void)close {
  // Closing the context may have closed it already.
  if (!_contents) {
    return;
  }
  content::WebContents* contents = _contents;
  [self detach];
  if (_keptContents) {
    _keptContents.reset();
    return;
  }
  [ECWindow deleteContents:contents];
}

- (void)contentsWillBeDestroyed {
  [self detach];
}

- (void)keepContents:(std::unique_ptr<content::WebContents>)contents {
  _keptContents = std::move(contents);
}

- (void)tabWillBeDeleted {
  if (!_contents) {
    return;
  }
  [self detach];
  __weak ECWebContents* weakSelf = self;
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(^{
        ECWebContents* tab = weakSelf;
        if ([tab.delegate respondsToSelector:@selector(webContentsDidClose:)]) {
          [tab.delegate webContentsDidClose:tab];
        }
      }));
}

+ (BOOL)performUnhandledKeyEvent:(const input::NativeWebKeyboardEvent&)event {
  return event.GetType() == blink::WebInputEvent::Type::kRawKeyDown &&
         [NSApp.mainMenu performKeyEquivalent:event.os_event.Get()];
}

// A reserved shortcut goes to the main menu before the renderer, as Chrome's
// tab and window shortcuts do, so a busy page cannot hold it. The menu may
// close the web contents.
- (BOOL)reservesKeyEvent:(const input::NativeWebKeyboardEvent&)event {
  NSEvent* ns_event = event.os_event.Get();
  return event.GetType() == blink::WebInputEvent::Type::kRawKeyDown &&
         ns_event &&
         [_delegate respondsToSelector:@selector
                    (webContents:reservesKeyEquivalent:)] &&
         [_delegate webContents:self reservesKeyEquivalent:ns_event] &&
         [NSApp.mainMenu performKeyEquivalent:ns_event];
}

- (BOOL)showContextMenuForFrame:(content::RenderFrameHost&)frame
                         params:(const content::ContextMenuParams&)params {
  if (![_delegate respondsToSelector:@selector(webContents:showContextMenu:)]) {
    return NO;
  }
  [_delegate webContents:self
         showContextMenu:[[ECContextMenu alloc] initWithFrame:frame
                                                       params:params]];
  return YES;
}

- (void)updateTargetURL:(const GURL&)url {
  if ([_delegate
          respondsToSelector:@selector(webContents:didUpdateTargetURL:)]) {
    [_delegate webContents:self
        didUpdateTargetURL:url.is_empty() ? nil : net::NSURLWithGURL(url)];
  }
}

// A link that wants a new tab or window asks the shell, which opens it from
// the click's modifier keys. Chrome places the rest (saving a link, a tab of
// an incognito window).
- (BOOL)openURL:(const content::OpenURLParams&)params {
  using Disposition = WindowOpenDisposition;
  Disposition disposition = params.disposition;
  if (!_contents ||
      (disposition != Disposition::kNewForegroundTab &&
       disposition != Disposition::kNewBackgroundTab &&
       disposition != Disposition::kNewWindow &&
       disposition != Disposition::kNewPopup)) {
    return NO;
  }
  [self requestNewWindowWithURL:params.url
                    disposition:disposition
                    userGesture:params.user_gesture];
  return YES;
}

- (void)didCreateContents:(content::WebContents*)contents {
  if (_contents) {
    [ECWebContents wrapContents:contents opener:self context:_context];
  }
}

- (BOOL)takesFullscreen {
  return _contents && [_delegate respondsToSelector:@selector
                                 (webContents:didEnterFullscreenForOrigin:)];
}

- (void)didEnterFullscreenForOrigin:(NSURL*)origin {
  if (_contents && _contents->IsFullscreen()) {
    [_delegate webContents:self didEnterFullscreenForOrigin:origin];
  }
}

- (void)didExitFullscreen {
  if (_contents) {
    [_delegate webContentsDidExitFullscreen:self];
  }
}

- (void)findString:(NSString*)string forward:(BOOL)forward {
  if (!_contents) {
    return;
  }
  find_in_page::FindTabHelper::FromWebContents(_contents.get())
      ->StartFinding(base::SysNSStringToUTF16(string), forward,
                     /*case_sensitive=*/false, /*find_match=*/true);
}

// An unchanged string would find the next match (FindTabHelper's find-next
// path); this keeps the active match and reports the results again.
- (void)findString:(NSString*)string {
  if (!_contents) {
    return;
  }
  find_in_page::FindTabHelper* helper =
      find_in_page::FindTabHelper::FromWebContents(_contents.get());
  std::u16string text = base::SysNSStringToUTF16(string);
  bool reports = [_delegate respondsToSelector:@selector
                            (webContents:didFindMatches:activeMatch:)];
  // FindTabHelper takes an empty string as a find-next of the old one.
  if (text.empty()) {
    helper->StopFinding(find_in_page::SelectionAction::kClear);
    if (reports) {
      [_delegate webContents:self didFindMatches:0 activeMatch:0];
    }
    return;
  }
  if (text != helper->find_text() || !helper->is_find_session_active()) {
    helper->StartFinding(text, /*forward_direction=*/true,
                         /*case_sensitive=*/false, /*find_match=*/true);
    return;
  }
  if (reports) {
    const find_in_page::FindNotificationDetails& result =
        helper->find_result();
    [_delegate webContents:self
            didFindMatches:result.number_of_matches()
               activeMatch:std::max(0, result.active_match_ordinal())];
  }
}

// Blink has no browser-side call to reveal the selection, so this scrolls to
// it in the focused frame from an isolated world, as content scripts run.
- (void)scrollSelectionIntoView {
  content::RenderFrameHost* frame =
      _contents ? _contents->GetFocusedFrame() : nullptr;
  if (!frame) {
    return;
  }
  frame->ExecuteJavaScriptInIsolatedWorld(
      uR"((() => {
        const selection = getSelection();
        if (!selection || !selection.rangeCount) return;
        const range = selection.getRangeAt(0);
        let node = range.startContainer;
        if (node.nodeType !== Node.ELEMENT_NODE) node = node.parentElement;
        if (!node) return;
        const rect = range.getBoundingClientRect();
        if (rect.width || rect.height) {
          node.scrollIntoView({block: 'nearest', inline: 'nearest'});
          const after = range.getBoundingClientRect();
          if (after.top < 0 || after.bottom > innerHeight) {
            scrollBy(0, after.top - innerHeight / 2);
          }
        } else {
          node.scrollIntoView({block: 'center', inline: 'nearest'});
        }
      })())",
      base::NullCallback(), ISOLATED_WORLD_ID_CHROME_INTERNAL);
}

- (void)stopFinding {
  if (!_contents) {
    return;
  }
  find_in_page::FindTabHelper::FromWebContents(_contents.get())
      ->StopFinding(find_in_page::SelectionAction::kKeep);
}

- (void)showConsole {
  if (!_contents) {
    return;
  }
  DevToolsWindow::OpenDevToolsWindow(_contents.get(),
                                     DevToolsToggleAction::ShowConsolePanel(),
                                     DevToolsOpenedByAction::kConsoleShortcut);
}

- (void)inspectElement {
  if (!_contents) {
    return;
  }
  DevToolsWindow::OpenDevToolsWindow(
      _contents.get(), DevToolsToggleAction::Inspect(),
      DevToolsOpenedByAction::kInspectorModeShortcut);
}

- (void)cut:(id)sender {
  if (_contents) {
    _contents->Cut();
  }
}

- (void)copy:(id)sender {
  if (_contents) {
    _contents->Copy();
  }
}

- (void)paste:(id)sender {
  if (_contents) {
    _contents->Paste();
  }
}

- (void)selectAll:(id)sender {
  if (_contents) {
    _contents->SelectAll();
  }
}

- (void)undo:(id)sender {
  if (_contents) {
    _contents->Undo();
  }
}

- (void)redo:(id)sender {
  if (_contents) {
    _contents->Redo();
  }
}

- (void)pasteAndMatchStyle:(id)sender {
  if (_contents) {
    _contents->PasteAndMatchStyle();
  }
}

@end

@implementation ECBrowserContext (SiteSettings)

- (NSDictionary<NSString*, NSNumber*>*)permissionsForOrigin:(NSURL*)origin {
  return SitePermissions(self.profile, net::GURLWithNSURL(origin));
}

- (void)setPermission:(NSString*)permission
              allowed:(BOOL)allowed
            forOrigin:(NSURL*)origin {
  SetSitePermission(self.profile, net::GURLWithNSURL(origin), permission,
                    allowed);
}

// As ZoomController's zoomPercent reads the level the host's pages get.
- (NSInteger)zoomPercentForHost:(NSString*)host {
  double level = content::HostZoomMap::GetDefaultForBrowserContext(self.profile)
                     ->GetZoomLevelForHostAndScheme(
                         url::kHttpsScheme, base::SysNSStringToUTF8(host));
  return static_cast<NSInteger>(blink::ZoomLevelToZoomFactor(level) * 100 +
                                0.5);
}

// A percentage at the default zoom removes the host's own level.
- (void)setZoomPercent:(NSInteger)percent forHost:(NSString*)host {
  content::HostZoomMap::GetDefaultForBrowserContext(self.profile)
      ->SetZoomLevelForHost(base::SysNSStringToUTF8(host),
                            blink::ZoomFactorToZoomLevel(percent / 100.0));
}

@end

void SetUpLoginPrompts() {
  LoginHandler::SetFactory(base::BindRepeating(
      [](const net::AuthChallengeInfo& auth_info,
         content::WebContents* web_contents,
         content::LoginDelegate::LoginAuthRequiredCallback callback)
          -> std::unique_ptr<LoginHandler> {
        return std::make_unique<LoginPrompt>(auth_info, web_contents,
                                             std::move(callback));
      }));
}

void SetUpJavaScriptDialogs() {
  tabs::TabFeatures::SetJavaScriptDialogDelegateFactory(base::BindRepeating(
      [](content::WebContents* contents)
          -> std::unique_ptr<javascript_dialogs::TabModalDialogManagerDelegate> {
        return std::make_unique<JavaScriptDialogDelegate>(contents);
      }));
  javascript_dialogs::AppModalDialogManager* manager =
      javascript_dialogs::AppModalDialogManager::GetInstance();
  javascript_dialogs::AppModalDialogManager::AppModalViewFactory chrome_factory =
      *manager->view_factory();
  manager->SetNativeDialogFactory(base::BindRepeating(
      [](const javascript_dialogs::AppModalDialogManager::AppModalViewFactory&
             chrome_factory,
         std::unique_ptr<javascript_dialogs::AppModalDialogController>
             controller) -> javascript_dialogs::AppModalDialogView* {
        if (![ECWebContents fromContents:controller->web_contents()]) {
          return chrome_factory.Run(std::move(controller));
        }
        return new AppModalDialog(std::move(controller));
      },
      chrome_factory));
}
