import { Controller } from "@hotwired/stimulus"
import { loadFirebase } from "../../services/firebase_loader"

const GENERIC_ERROR = "Something went wrong. Please try again."
const TOO_MANY_ATTEMPTS = "Too many failed attempts. Please try again later."

const CHANGE_ERRORS = {
  "auth/invalid-credential": "Your current password is incorrect.",
  "auth/wrong-password": "Your current password is incorrect.",
  "auth/user-not-found": "Your current password is incorrect.",
  "auth/weak-password": "Password must be at least 6 characters.",
  "auth/too-many-requests": TOO_MANY_ATTEMPTS
}

const RESET_ERRORS = {
  "auth/too-many-requests": TOO_MANY_ATTEMPTS
}

// Connects to data-controller="books--change-password"
//
// Passwords go from these inputs to Firebase and nowhere else: never to Rails,
// never to the console, and never trimmed, because spaces are part of them.
export default class extends Controller {
  static targets = ["currentPassword", "newPassword", "visibilityButton", "submitButton", "resetButton", "message"]
  static values = { email: String, firebaseSrc: String }

  // The submit button ships disabled, so the form cannot be submitted natively
  // before this controller is listening.
  connect() {
    this.setBusy(false)
  }

  async submit(event) {
    event.preventDefault()

    await this.run(CHANGE_ERRORS, async (emailProvider) => {
      await emailProvider.changePassword(
        this.emailValue,
        this.currentPasswordTarget.value,
        this.newPasswordTarget.value
      )
      this.currentPasswordTarget.value = ""
      this.newPasswordTarget.value = ""
      this.showNewPassword(false)
      return "Your password has been changed."
    })
  }

  async sendReset() {
    await this.run(RESET_ERRORS, async (emailProvider) => {
      await emailProvider.sendPasswordReset(this.emailValue)
      return `We sent a reset link to ${this.emailValue}. Check your junk folder if it doesn't arrive.`
    })
  }

  toggleVisibility() {
    this.showNewPassword(this.newPasswordTarget.type === "password")
  }

  // Turbo blanks password inputs in the page copy it keeps for Back. A revealed
  // password is a text input, so it has to be covered before the copy is made.
  hideNewPassword() {
    this.showNewPassword(false)
  }

  showNewPassword(visible) {
    this.newPasswordTarget.type = visible ? "text" : "password"
    this.visibilityButtonTarget.textContent = visible ? "Hide" : "Show"
  }

  // One request at a time. `work` returns the message to show when it succeeds.
  async run(errorMessages, work) {
    this.setBusy(true)
    this.clearMessage()

    try {
      const { emailProvider } = await loadFirebase(this.firebaseSrcValue)
      this.showMessage(await work(emailProvider), "alert-success")
    } catch (error) {
      this.showMessage(errorMessages[error.code] || GENERIC_ERROR, "alert-error")
    } finally {
      this.setBusy(false)
    }
  }

  setBusy(busy) {
    this.submitButtonTarget.disabled = busy
    this.resetButtonTarget.disabled = busy
  }

  showMessage(text, style) {
    this.messageTarget.textContent = text
    this.messageTarget.className = `alert ${style} mt-4`
  }

  clearMessage() {
    this.messageTarget.textContent = ""
    this.messageTarget.className = ""
  }
}
