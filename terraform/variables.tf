variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Name prefix for every resource. Also the ALB name, which is limited to 32 characters."
  type        = string
  default     = "cloud-in-ten-ec2"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,25}$", var.project))
    error_message = "project must be lowercase, 2-26 chars, start with a letter, and contain only letters, digits and dashes."
  }
}

variable "instance_type" {
  description = "EC2 instance type for the Auto Scaling group."
  type        = string
  default     = "t3.micro"
}

variable "app_port" {
  description = "Port the jar listens on inside the instance. Set SERVER_PORT in the systemd unit."
  type        = number
  default     = 8080
}

variable "health_check_path" {
  description = "Path the load balancer polls. Spring Boot actuator: /actuator/health."
  type        = string
  default     = "/actuator/health"
}

variable "jar_key" {
  description = "Object key the instance downloads at boot. CI overwrites this key, then triggers an instance refresh."
  type        = string
  default     = "app/current.jar"
}

variable "jar_path" {
  description = "Local fat jar to upload during apply. Absolute, or relative to the terraform/ directory. Leave empty to let CI own the upload."
  type        = string
  default     = ""
}

variable "log_retention_days" {
  description = "Retention for the application log group, in days."
  type        = number
  default     = 14

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "CloudWatch accepts only these retention values: 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653."
  }
}

variable "alarm_email" {
  description = "Address subscribed to the alarm topic. Empty creates the topic without a subscriber."
  type        = string
  default     = ""
}

variable "github_repo" {
  description = "GitHub repository allowed to assume the deploy role, as owner/name."
  type        = string
  default     = "MeshGuard-Labs/simple-springboot"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.30.0.0/16"
}

variable "tags" {
  description = "Extra tags applied to every resource."
  type        = map(string)
  default = {
    ManagedBy = "terraform"
    Project   = "cloud-in-ten"
  }
}
