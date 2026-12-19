resource "google_monitoring_alert_policy" "vm_high_cpu" {
  display_name = "OTel Collector VM - Sustained High CPU"
  combiner     = "OR"
  enabled      = true

  notification_channels = var.notification_channel_ids

  conditions {
    display_name = "CPU utilization above 90% for 5 minutes"

    condition_threshold {
      filter          = "resource.type = \"gce_instance\" AND metric.type = \"compute.googleapis.com/instance/cpu/utilization\" AND metric.labels.instance_name = \"${google_compute_instance.otel_vm.name}\""
      comparison      = "COMPARISON_GT"
      threshold_value = 0.9
      duration        = "300s"

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }

      trigger {
        count = 1
      }
    }
  }

  alert_strategy {
    auto_close = "1800s"
  }
}

resource "google_monitoring_alert_policy" "vm_high_disk_read_iops" {
  display_name = "OTel Collector VM - Elevated Disk Read IOPS"
  combiner     = "OR"
  enabled      = true

  notification_channels = var.notification_channel_ids

  conditions {
    display_name = "Disk read IOPS above 50/s for 5 minutes"

    condition_threshold {
      filter          = "resource.type = \"gce_instance\" AND metric.type = \"compute.googleapis.com/instance/disk/read_ops_count\" AND metric.labels.instance_name = \"${google_compute_instance.otel_vm.name}\""
      comparison      = "COMPARISON_GT"
      threshold_value = 50
      duration        = "300s"

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_RATE"
      }

      trigger {
        count = 1
      }
    }
  }

  alert_strategy {
    auto_close = "1800s"
  }
}
