package com.muhamed.smart_sheet

import android.content.ActivityNotFoundException
import android.content.Intent
import android.provider.ContactsContract
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private val CHANNEL = "com.smart_sheet/app_control"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL
        ).setMethodCallHandler { call, result ->

            when (call.method) {

                // 🔄 إعادة تشغيل التطبيق (تعمل على Emulator + Device)
                "restartApp" -> {
                    try {
                        Log.d("APP_CONTROL", "restartApp CALLED")

                        val intent =
                            packageManager.getLaunchIntentForPackage(packageName)

                        intent?.addFlags(
                            Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_CLEAR_TASK or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP
                        )

                        startActivity(intent)
                        result.success(true)

                    } catch (e: Exception) {
                        result.error("RESTART_ERROR", e.message, null)
                    }
                }

                // 📇 فتح شاشة إضافة/تعديل جهة اتصال في سجل الهاتف
                "addContactToPhone" -> {
                    try {
                        val name = (call.argument<String>("name") ?: "").trim()
                        val phone = (call.argument<String>("phone") ?: "").trim()
                        val secondaryPhone =
                            (call.argument<String>("secondaryPhone") ?: "").trim()
                        val email = (call.argument<String>("email") ?: "").trim()
                        val mode = call.argument<String>("mode") ?: "insert"

                        if (phone.isEmpty()) {
                            result.error("INVALID_PHONE", "Phone number is empty", null)
                            return@setMethodCallHandler
                        }

                        val launched = launchContactIntent(
                            name = name,
                            phone = phone,
                            secondaryPhone = secondaryPhone,
                            email = email,
                            mode = mode
                        )
                        if (launched) {
                            result.success(true)
                        } else {
                            result.error(
                                "NO_CONTACTS_APP",
                                "No contacts application found",
                                null
                            )
                        }
                    } catch (e: Exception) {
                        result.error("ADD_CONTACT_ERROR", e.message, null)
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun buildInsertIntent(
        mimeType: String,
        name: String,
        phone: String,
        secondaryPhone: String,
        email: String
    ): Intent {
        return Intent(ContactsContract.Intents.Insert.ACTION).apply {
            type = mimeType
            if (name.isNotEmpty()) {
                putExtra(ContactsContract.Intents.Insert.NAME, name)
            }
            putExtra(ContactsContract.Intents.Insert.PHONE, phone)
            putExtra(
                ContactsContract.Intents.Insert.PHONE_TYPE,
                ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE
            )
            if (secondaryPhone.isNotEmpty() && secondaryPhone != phone) {
                putExtra(ContactsContract.Intents.Insert.SECONDARY_PHONE, secondaryPhone)
                putExtra(
                    ContactsContract.Intents.Insert.SECONDARY_PHONE_TYPE,
                    ContactsContract.CommonDataKinds.Phone.TYPE_OTHER
                )
            }
            if (email.isNotEmpty()) {
                putExtra(ContactsContract.Intents.Insert.EMAIL, email)
            }
            putExtra("finishActivityOnSaveCompleted", true)
        }
    }

    private fun launchContactIntent(
        name: String,
        phone: String,
        secondaryPhone: String,
        email: String,
        mode: String
    ): Boolean {
        val candidates = mutableListOf<Intent>()

        if (mode == "insertOrEdit") {
            candidates.add(
                Intent(Intent.ACTION_INSERT_OR_EDIT).apply {
                    type = ContactsContract.Contacts.CONTENT_ITEM_TYPE
                    if (name.isNotEmpty()) {
                        putExtra(ContactsContract.Intents.Insert.NAME, name)
                    }
                    putExtra(ContactsContract.Intents.Insert.PHONE, phone)
                    putExtra(
                        ContactsContract.Intents.Insert.PHONE_TYPE,
                        ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE
                    )
                    if (email.isNotEmpty()) {
                        putExtra(ContactsContract.Intents.Insert.EMAIL, email)
                    }
                    putExtra("finishActivityOnSaveCompleted", true)
                }
            )
        }

        candidates.add(
            buildInsertIntent(
                mimeType = ContactsContract.RawContacts.CONTENT_TYPE,
                name = name,
                phone = phone,
                secondaryPhone = secondaryPhone,
                email = email
            )
        )
        candidates.add(
            buildInsertIntent(
                mimeType = ContactsContract.Contacts.CONTENT_TYPE,
                name = name,
                phone = phone,
                secondaryPhone = secondaryPhone,
                email = email
            )
        )

        for (intent in candidates) {
            try {
                startActivity(intent)
                return true
            } catch (_: ActivityNotFoundException) {
                // جرب الصيغة التالية
            }
        }
        return false
    }
}
