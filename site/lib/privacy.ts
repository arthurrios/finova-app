/**
 * The app's privacy policy, word for word from the page it replaces
 * (finova-privacy-policy.vercel.app, last updated 7/12/2025). Only the layout is new.
 * The text is English only and still says "Finova"; changing it is Arthur's call.
 */
export type Block = { t: 'p' | 'h3'; text: string } | { t: 'ul'; items: string[] };
export type Section = { title: string; blocks: Block[] };

export const POLICY = {
  title: 'Finova - Privacy Policy',
  updated: '7/12/2025',
  effective: '7/12/2025',
  email: 'arthur.rios007@gmail.com',
  sections: [
  {
    "title": "1. Introduction",
    "blocks": [
      {
        "t": "p",
        "text": "Welcome to Finova (\"App\"), your personal finance management application. This Privacy Policy explains how we collect, use, disclose, and safeguard your information when you use our mobile application. We understand that financial data is highly sensitive, and we are committed to protecting your privacy and securing your personal financial information. Please read this privacy policy carefully. If you do not agree with the terms of this privacy policy, please do not access the application."
      },
      {
        "t": "p",
        "text": "We reserve the right to make changes to this Privacy Policy at any time and for any reason. We will alert you about any changes by updating the \"Last updated\" date of this Privacy Policy."
      }
    ]
  },
  {
    "title": "2. Information We Collect",
    "blocks": [
      {
        "t": "p",
        "text": "Finova collects various types of information to provide you with our personal finance management services. The information we collect includes:"
      },
      {
        "t": "h3",
        "text": "Account and Authentication Information"
      },
      {
        "t": "ul",
        "items": [
          "Email Address: Used for account creation and authentication",
          "Name: Display name for your account personalization",
          "Authentication Data: Firebase authentication tokens and Google Sign-In credentials",
          "Biometric Preferences: Face ID/Touch ID settings (stored locally on your device)"
        ]
      },
      {
        "t": "h3",
        "text": "Financial Information"
      },
      {
        "t": "ul",
        "items": [
          "Transaction Data: Income and expense amounts, descriptions, dates, and categories",
          "Budget Information: Monthly budget amounts and spending limits",
          "Recurring Transactions: Recurring income and expense patterns",
          "Installment Data: Payment plans and installment tracking information",
          "Financial Categories: Spending categories like meals, transportation, salary, etc."
        ]
      },
      {
        "t": "h3",
        "text": "Device and Usage Information"
      },
      {
        "t": "ul",
        "items": [
          "Device Information: iOS device model, operating system version",
          "App Usage Data: Features used, session duration, crash reports",
          "Device Identifiers: Unique device identifiers for data isolation and security"
        ]
      },
      {
        "t": "h3",
        "text": "Profile and Preferences"
      },
      {
        "t": "ul",
        "items": [
          "Profile Images: Optional profile photos (stored securely on device)",
          "App Preferences: Currency settings, notification preferences",
          "Security Settings: Authentication preferences and security features"
        ]
      }
    ]
  },
  {
    "title": "3. How We Use Your Information",
    "blocks": [
      {
        "t": "p",
        "text": "Finova uses your information solely to provide you with personal finance management services and improve your experience. We use your information for the following purposes:"
      },
      {
        "t": "h3",
        "text": "Core App Functionality"
      },
      {
        "t": "ul",
        "items": [
          "Account Management: Create, maintain, and secure your Finova account",
          "Financial Tracking: Store and organize your income, expenses, and budget data",
          "Transaction Processing: Handle recurring transactions and installment tracking",
          "Data Synchronization: Sync your data securely across your devices",
          "Budget Analysis: Calculate spending patterns and budget performance"
        ]
      },
      {
        "t": "h3",
        "text": "Security and Authentication"
      },
      {
        "t": "ul",
        "items": [
          "User Authentication: Verify your identity through Firebase and Google Sign-In",
          "Data Isolation: Ensure your financial data is accessible only to you",
          "Biometric Security: Enable Face ID/Touch ID for enhanced security",
          "Session Management: Maintain secure app sessions and automatic sign-out"
        ]
      },
      {
        "t": "h3",
        "text": "App Improvement and Support"
      },
      {
        "t": "ul",
        "items": [
          "Performance Monitoring: Analyze app performance and fix technical issues",
          "Feature Development: Understand usage patterns to improve features",
          "Customer Support: Provide technical assistance when needed",
          "Security Monitoring: Detect and prevent unauthorized access attempts"
        ]
      }
    ]
  },
  {
    "title": "4. Information Sharing and Disclosure",
    "blocks": [
      {
        "t": "p",
        "text": "Finova does NOT sell or rent your personal financial data to third parties. We only share your information in the following limited circumstances:"
      },
      {
        "t": "h3",
        "text": "Service Providers We Use"
      },
      {
        "t": "ul",
        "items": [
          "Firebase (Google): Authentication services and secure cloud infrastructure",
          "Google Sign-In: Optional authentication method",
          "Apple iCloud: Device-level data synchronization (when enabled)",
          "Crash Analytics: Anonymous crash reporting for app improvement"
        ]
      },
      {
        "t": "h3",
        "text": "Legal Requirements"
      },
      {
        "t": "p",
        "text": "We may disclose your information if required by law, court order, or government request, or if we believe disclosure is necessary to protect our rights, your safety, or the safety of others."
      },
      {
        "t": "h3",
        "text": "Data Isolation and Privacy"
      },
      {
        "t": "p",
        "text": "Your financial data is isolated using your unique Firebase UID. This means your transactions, budgets, and financial information are stored separately from other users and cannot be accessed by unauthorized parties, including other Finova users."
      }
    ]
  },
  {
    "title": "5. Security of Your Financial Information",
    "blocks": [
      {
        "t": "p",
        "text": "Finova implements multiple layers of security to protect your sensitive financial data:"
      },
      {
        "t": "h3",
        "text": "Technical Security Measures"
      },
      {
        "t": "ul",
        "items": [
          "Data Encryption: All financial data is encrypted both in transit and at rest",
          "Firebase Security: Utilizes Google Firebase's enterprise-grade security infrastructure",
          "User Isolation: Each user's data is completely isolated using unique Firebase UIDs",
          "Secure Authentication: Multi-factor authentication with Firebase and Google Sign-In",
          "Local Device Security: Biometric authentication (Face ID/Touch ID) when available"
        ]
      },
      {
        "t": "h3",
        "text": "Data Storage Security"
      },
      {
        "t": "ul",
        "items": [
          "Secure Local Storage: Financial data stored securely on your device using iOS security frameworks",
          "No Cloud Financial Data: Your transaction details are not stored in third-party cloud services",
          "Automatic Data Migration: Secure migration of data when switching devices",
          "Session Management: Automatic logout and session timeout for security"
        ]
      },
      {
        "t": "h3",
        "text": "Access Controls"
      },
      {
        "t": "p",
        "text": "We implement strict access controls and monitoring to ensure that only you can access your financial data. Despite our security measures, no system is completely secure. We recommend using strong passwords and enabling biometric authentication for additional security."
      }
    ]
  },
  {
    "title": "6. Policy for Children",
    "blocks": [
      {
        "t": "p",
        "text": "We do not knowingly solicit information from or market to children under the age of 13. If we learn that we have collected personal information from a child under age 13 without verification of parental consent, we will delete that information as quickly as possible. If you become aware of any data we have collected from children under age 13, please contact us using the contact information provided below."
      }
    ]
  },
  {
    "title": "7. Controls for Do-Not-Track Features",
    "blocks": [
      {
        "t": "p",
        "text": "Most web browsers and some mobile operating systems include a Do-Not-Track (\"DNT\") feature or setting you can activate to signal your privacy preference not to have data about your online browsing activities monitored and collected. No uniform technology standard for recognizing and implementing DNT signals has been finalized. As such, we do not currently respond to DNT browser signals or any other mechanism that automatically communicates your choice not to be tracked online."
      }
    ]
  },
  {
    "title": "8. Options Regarding Your Information",
    "blocks": [
      {
        "t": "h3",
        "text": "Account Information"
      },
      {
        "t": "p",
        "text": "You may at any time review or change the information in your account or terminate your account by:"
      },
      {
        "t": "ul",
        "items": [
          "Logging into your account settings and updating your account",
          "Contacting us using the contact information provided below"
        ]
      },
      {
        "t": "h3",
        "text": "Emails and Communications"
      },
      {
        "t": "p",
        "text": "If you no longer wish to receive correspondence, emails, or other communications from us, you may opt-out by contacting us using the contact information provided below or by following the unsubscribe instructions included in each communication."
      }
    ]
  },
  {
    "title": "9. California Privacy Rights",
    "blocks": [
      {
        "t": "p",
        "text": "California Civil Code Section 1798.83, also known as the \"Shine The Light\" law, permits our users who are California residents to request and obtain from us, once a year and free of charge, information about categories of personal information (if any) we disclosed to third parties for direct marketing purposes and the names and addresses of all third parties with which we shared personal information in the immediately preceding calendar year."
      }
    ]
  },
  {
    "title": "10. Contact Us",
    "blocks": [
      {
        "t": "p",
        "text": "If you have questions or comments about this Privacy Policy, please contact us at:"
      },
      {
        "t": "p",
        "text": "Finova Development Team"
      },
      {
        "t": "p",
        "text": "Arthur Rios - Lead Developer"
      },
      {
        "t": "p",
        "text": "Email: arthur.rios007@gmail.com"
      }
    ]
  }
] as Section[],
};
