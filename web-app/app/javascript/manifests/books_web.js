import { application } from "../controllers/application"
import "./web_shared"

import Books__AdSlotController from "../controllers/books/ad_slot_controller"
application.register("books--ad-slot", Books__AdSlotController)

import Books__AdsController from "../controllers/books/ads_controller"
application.register("books--ads", Books__AdsController)

import Books__BookSubmissionDialogController from "../controllers/books/book_submission_dialog_controller"
application.register("books--book-submission-dialog", Books__BookSubmissionDialogController)

import Books__BookSubmissionsController from "../controllers/books/book_submissions_controller"
application.register("books--book-submissions", Books__BookSubmissionsController)

import Books__CategorySearchController from "../controllers/books/category_search_controller"
application.register("books--category-search", Books__CategorySearchController)

import Books__ChangePasswordController from "../controllers/books/change_password_controller"
application.register("books--change-password", Books__ChangePasswordController)

import Books__DropdownCloseController from "../controllers/books/dropdown_close_controller"
application.register("books--dropdown-close", Books__DropdownCloseController)

import Books__FilterController from "../controllers/books/filter_controller"
application.register("books--filter", Books__FilterController)

import Books__GoodreadsImportProgressController from "../controllers/books/goodreads_import_progress_controller"
application.register("books--goodreads-import-progress", Books__GoodreadsImportProgressController)

import Books__NavDrawerController from "../controllers/books/nav_drawer_controller"
application.register("books--nav-drawer", Books__NavDrawerController)

import Books__ReadingGoalStateController from "../controllers/books/reading_goal_state_controller"
application.register("books--reading-goal-state", Books__ReadingGoalStateController)
