package com.longjs.hydrospeak

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 桌面小组件：连续天数、今天练了几分钟、待复习几张、每日一词。
 * 数据由应用写入（HomeWidget.saveWidgetData）；日期变了而应用还没打开时，显示“今天还没练”。
 * 点一下打开应用的复习页。
 */
class HydroSpeakWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val today = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
        val fresh = widgetData.getString("hs_date", "") == today
        val streak = widgetData.getString("hs_streak", null) ?: "打开 HydroSpeak 开始练习"
        val todayLine = if (fresh) widgetData.getString("hs_today", "") ?: "" else "今天还没练 · 点这里开始"
        val word = widgetData.getString("hs_word", "") ?: ""
        val wordZh = widgetData.getString("hs_word_zh", "") ?: ""
        for (id in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.hydrospeak_widget)
            views.setTextViewText(R.id.widget_streak, if (fresh) streak else "今天还没练")
            views.setTextViewText(R.id.widget_today, todayLine)
            views.setTextViewText(R.id.widget_word, word)
            views.setTextViewText(R.id.widget_word_zh, wordZh)
            views.setOnClickPendingIntent(
                R.id.widget_root,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("hydrospeak://widget/review")),
            )
            appWidgetManager.updateAppWidget(id, views)
        }
    }
}
